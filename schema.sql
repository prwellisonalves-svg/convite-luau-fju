-- LUAU FJU FOREVER - banco do convite e do painel (Supabase / PostgreSQL)
-- Rode inteiro no SQL Editor de um projeto NOVO.
-- Se der "relation already exists", a versão antiga das tabelas já foi criada
-- ali: nada é alterado. Veja se há dados nelas antes de apagar.

begin;

-- 1. Validação de CPF (só dígitos, com os dois dígitos verificadores)
create function public.cpf_valido(p text)
returns boolean
language plpgsql
immutable
set search_path = ''
as $$
declare
  soma int;
  dv int;
  n int;
begin
  if p is null or p !~ '^[0-9]{11}$' or p ~ '^([0-9])\1{10}$' then
    return false;
  end if;
  for n in 9..10 loop
    soma := 0;
    for i in 1..n loop
      soma := soma + substr(p, i, 1)::int * (n + 2 - i);
    end loop;
    dv := (soma * 10) % 11;
    if dv = 10 then dv := 0; end if;
    if dv <> substr(p, n + 1, 1)::int then return false; end if;
  end loop;
  return true;
end;
$$;

-- 2. Inscrições
create table public.inscricoes_luau_fju (
  id bigint generated always as identity primary key,
  numero_sorteio integer not null constraint numero_sorteio_unico unique,
  estado text not null check (char_length(estado) between 2 and 40),
  regiao text check (char_length(regiao) between 2 and 40), -- só São Paulo
  local text check (char_length(local) <= 200),
  endereco text check (char_length(endereco) <= 300),
  dia text check (char_length(dia) <= 20),
  horario text check (char_length(horario) <= 20),
  convidados text not null check (convidados in (
    'Só eu', '1 Convidado', '2 Convidados', '3 Convidados',
    '4 Convidados', '5 Convidados', 'Mais de 5 convidados')),
  nome_completo text not null check (char_length(trim(nome_completo)) between 5 and 120),
  whatsapp text not null check (whatsapp ~ '^[1-9][0-9]{9,10}$'),
  data_nascimento date not null check (data_nascimento >= date '1900-01-01'),
  cpf text not null
    constraint cpf_invalido check (public.cpf_valido(cpf))
    constraint cpf_unico unique,
  aceite_lgpd boolean, -- vazio nas inscrições feitas antes de a marcação voltar
  aceite_versao text not null check (char_length(aceite_versao) <= 20),
  autorizacao_responsavel boolean not null default false,
  criado_em timestamptz not null default now(),
  constraint nascimento_no_passado check (
    data_nascimento <= (criado_em at time zone 'America/Sao_Paulo')::date),
  constraint menor_precisa_autorizacao check (
    autorizacao_responsavel
    or data_nascimento <= ((criado_em at time zone 'America/Sao_Paulo') - interval '18 years')::date)
);

-- Número do sorteio: 1, 2, 3... na ordem das inscrições, sem pular
create table public.contador_luau_fju (
  unico boolean primary key default true check (unico),
  ultimo integer not null default 0
);
insert into public.contador_luau_fju default values;
alter table public.contador_luau_fju enable row level security;
revoke all on public.contador_luau_fju from anon, authenticated;

-- Se a inscrição for recusada (CPF repetido, por exemplo), o número volta
create function public.numerar_inscricao_luau()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.contador_luau_fju set ultimo = ultimo + 1 where unico returning ultimo into new.numero_sorteio;
  return new;
end;
$$;
revoke execute on function public.numerar_inscricao_luau() from public, anon, authenticated;
create trigger numerar_inscricao before insert on public.inscricoes_luau_fju
  for each row execute function public.numerar_inscricao_luau();

-- O convite se inscreve por aqui e recebe só o próprio número de volta
create function public.inscrever_luau(dados jsonb)
returns integer
language sql
volatile
security definer
set search_path = ''
as $$
  insert into public.inscricoes_luau_fju (
    estado, regiao, local, endereco, dia, horario, convidados, nome_completo,
    whatsapp, data_nascimento, cpf, aceite_lgpd, aceite_versao, autorizacao_responsavel)
  values (
    dados->>'estado', dados->>'regiao', dados->>'local', dados->>'endereco', dados->>'dia',
    dados->>'horario', dados->>'convidados', dados->>'nome_completo', dados->>'whatsapp',
    (dados->>'data_nascimento')::date, dados->>'cpf', (dados->>'aceite_lgpd')::boolean,
    dados->>'aceite_versao', coalesce((dados->>'autorizacao_responsavel')::boolean, false))
  returning numero_sorteio;
$$;
revoke execute on function public.inscrever_luau(jsonb) from public, authenticated;
grant execute on function public.inscrever_luau(jsonb) to anon, authenticated;

-- Quem já se inscreveu preenche de novo e recebe o número de antes, para refazer a foto.
-- Só responde com CPF e nascimento certos, e nunca devolve nome, WhatsApp ou CPF.
create function public.minha_inscricao_luau(p_cpf text, p_nascimento date)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('numero', numero_sorteio, 'estado', estado, 'regiao', regiao)
  from public.inscricoes_luau_fju
  where cpf = p_cpf and data_nascimento = p_nascimento;
$$;
revoke execute on function public.minha_inscricao_luau(text, date) from public, authenticated;
grant execute on function public.minha_inscricao_luau(text, date) to anon, authenticated;

-- 3. Ganhadores: cada inscrição só pode ganhar uma vez
create table public.sorteios_luau_fju (
  id bigint generated always as identity primary key,
  inscricao_id bigint not null
    constraint ganhador_unico unique
    references public.inscricoes_luau_fju (id) on delete cascade,
  filtro text not null default 'Brasil inteiro' check (char_length(filtro) <= 40),
  sorteado_em timestamptz not null default now()
);

-- 4. Quem pode entrar no painel (login sozinho não basta)
create table public.admins_luau_fju (
  user_id uuid primary key references auth.users (id) on delete cascade,
  email text not null,
  principal boolean not null default false,        -- só ele adiciona e remove outros
  senha_provisoria boolean not null default false, -- true até trocar no 1º acesso
  criado_em timestamptz not null default now()
);

-- Com senha provisória ainda não lê nada: primeiro precisa trocar
create function public.sou_admin_luau()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.admins_luau_fju
    where user_id = (select auth.uid()) and not senha_provisoria
  );
$$;

-- O painel pergunta qual é o acesso de quem entrou
create function public.meu_acesso_luau()
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select case when senha_provisoria then 'provisoria'
                when principal then 'principal'
                else 'admin' end
    from public.admins_luau_fju where user_id = (select auth.uid())
  ), 'nenhum');
$$;

-- 5. Sorteio feito no banco: considera todos e pula quem já ganhou
create function public.sortear_luau(p_estado text default null, p_regiao text default null)
returns setof public.inscricoes_luau_fju
language sql
volatile
security invoker
set search_path = ''
as $$
  select i.*
  from public.inscricoes_luau_fju i
  where (p_estado is null or i.estado = p_estado)
    and (p_regiao is null or i.regiao = p_regiao)
    and not exists (
      select 1 from public.sorteios_luau_fju s where s.inscricao_id = i.id)
  order by gen_random_uuid()
  limit 1;
$$;

-- Painel leve: totais por estado e bloco, já somados no banco (só administrador vê)
create function public.resumo_luau()
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  with g as (
    select i.estado, i.regiao, count(*) as presentes, max(i.id) as ultimo,
      sum(case i.convidados when '1 Convidado' then 1 when '2 Convidados' then 2 when '3 Convidados' then 3
        when '4 Convidados' then 4 when '5 Convidados' then 5 when 'Mais de 5 convidados' then 6 else 0 end) as convidados,
      count(s.id) as ganhadores
    from public.inscricoes_luau_fju i
    left join public.sorteios_luau_fju s on s.inscricao_id = i.id
    group by i.estado, i.regiao
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'estado', g.estado, 'regiao', g.regiao, 'presentes', g.presentes, 'convidados', g.convidados,
    'ganhadores', g.ganhadores, 'ultimo', g.ultimo, 'local', u.local, 'dia', u.dia, 'horario', u.horario)), '[]'::jsonb)
  from g join public.inscricoes_luau_fju u on u.id = g.ultimo;
$$;

-- Participantes, um pedaço por vez, da inscrição mais nova para a mais antiga.
-- O total só vem no primeiro pedaço (p_antes vazio).
create function public.participantes_luau(
  p_estado text default null, p_regiao text default null, p_convidados text default null,
  p_busca text default null, p_antes bigint default null, p_limite integer default 50)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  with b as (
    select lower(coalesce(trim(p_busca), '')) as texto,
      case when p_busca ~* '[a-zà-ú]' then '' else regexp_replace(coalesce(p_busca, ''), '\D', '', 'g') end as numeros
  ), f as (
    select i.*
    from public.inscricoes_luau_fju i, b
    where (p_estado is null or i.estado = p_estado)
      and (p_regiao is null or i.regiao = p_regiao)
      and (p_convidados is null or i.convidados = p_convidados)
      and (b.texto = ''
        or position(b.texto in lower(i.nome_completo || ' ' || i.estado || ' ' || coalesce(i.regiao, ''))) > 0
        or (b.numeros <> '' and (
          i.numero_sorteio::text = ltrim(b.numeros, '0')
          or position(b.numeros in i.cpf) > 0
          or position(b.numeros in i.whatsapp) > 0)))
  ), p as (
    select f.* from f
    where p_antes is null or f.id < p_antes
    order by f.id desc
    limit least(greatest(p_limite, 1), 1000)
  )
  select jsonb_build_object(
    'total', case when p_antes is null then (select count(*) from f) end,
    'linhas', coalesce((
      select jsonb_agg(to_jsonb(p) || jsonb_build_object('ganhou', s.id is not null) order by p.id desc)
      from p left join public.sorteios_luau_fju s on s.inscricao_id = p.id), '[]'::jsonb));
$$;

-- 6. Permissões
alter table public.inscricoes_luau_fju enable row level security;
alter table public.sorteios_luau_fju enable row level security;
alter table public.admins_luau_fju enable row level security;

revoke all on public.inscricoes_luau_fju, public.sorteios_luau_fju, public.admins_luau_fju
  from anon, authenticated;

-- Visitante: só envia, não lê nada e não escolhe id, número nem data de criação
grant insert (estado, regiao, local, endereco, dia, horario, convidados, nome_completo,
              whatsapp, data_nascimento, cpf, aceite_lgpd, aceite_versao,
              autorizacao_responsavel)
  on public.inscricoes_luau_fju to anon;
create policy "Visitante se inscreve" on public.inscricoes_luau_fju
  for insert to anon with check (true);

-- Admin: lê inscrições, lê e registra ganhadores
grant select on public.inscricoes_luau_fju to authenticated;
grant select on public.sorteios_luau_fju to authenticated;
grant insert (inscricao_id, filtro) on public.sorteios_luau_fju to authenticated;
create policy "Admin le inscricoes" on public.inscricoes_luau_fju
  for select to authenticated using ((select public.sou_admin_luau()));
create policy "Admin le ganhadores" on public.sorteios_luau_fju
  for select to authenticated using ((select public.sou_admin_luau()));
create policy "Admin registra ganhador" on public.sorteios_luau_fju
  for insert to authenticated with check ((select public.sou_admin_luau()));

revoke execute on function public.sou_admin_luau() from public, anon;
revoke execute on function public.sortear_luau(text, text) from public, anon;
grant execute on function public.sou_admin_luau() to authenticated;
revoke execute on function public.meu_acesso_luau() from public, anon;
grant execute on function public.meu_acesso_luau() to authenticated;
-- Só a função do servidor (supabase/functions/administradores) mexe nesta lista
grant select, insert, update, delete on public.admins_luau_fju to service_role;
grant execute on function public.sortear_luau(text, text) to authenticated;
revoke execute on function public.resumo_luau() from public, anon;
revoke execute on function public.participantes_luau(text, text, text, text, bigint, integer) from public, anon;
grant execute on function public.resumo_luau() to authenticated;
grant execute on function public.participantes_luau(text, text, text, text, bigint, integer) to authenticated;
grant execute on function public.cpf_valido(text) to anon, authenticated;

-- Quem confirma presença sem participar do sorteio: nenhum dado pessoal é guardado
create table public.presencas_luau_fju (
  id bigint generated always as identity primary key,
  estado text not null check (char_length(estado) between 2 and 40),
  regiao text check (char_length(regiao) between 2 and 40),
  convidados text not null check (convidados in ('Só eu', '1 Convidado', '2 Convidados', '3 Convidados',
    '4 Convidados', '5 Convidados', 'Mais de 5 convidados')),
  criado_em timestamptz not null default now()
);
alter table public.presencas_luau_fju enable row level security;
revoke all on public.presencas_luau_fju from anon, authenticated;
grant select on public.presencas_luau_fju to authenticated;
create policy "admin le presencas" on public.presencas_luau_fju
  for select to authenticated using ((select public.sou_admin_luau()));

create function public.confirmar_presenca_luau(p_estado text, p_regiao text, p_convidados text)
returns void
language sql
volatile
security definer
set search_path = ''
as $$
  insert into public.presencas_luau_fju (estado, regiao, convidados) values (p_estado, p_regiao, p_convidados);
$$;
revoke execute on function public.confirmar_presenca_luau(text, text, text) from public;
grant execute on function public.confirmar_presenca_luau(text, text, text) to anon, authenticated;

create function public.resumo_presencas_luau()
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(g)), '[]'::jsonb) from (
    select estado, regiao, count(*) as presentes,
      sum(case convidados when '1 Convidado' then 1 when '2 Convidados' then 2 when '3 Convidados' then 3
        when '4 Convidados' then 4 when '5 Convidados' then 5 when 'Mais de 5 convidados' then 6 else 0 end) as convidados
    from public.presencas_luau_fju group by estado, regiao) g;
$$;
revoke execute on function public.resumo_presencas_luau() from public, anon;
grant execute on function public.resumo_presencas_luau() to authenticated;

commit;

-- 7. DEPOIS: crie o administrador principal em Authentication > Users e libere o
--    acesso dele, trocando o e-mail e rodando só esta linha (sem os traços).
--    Os outros ele adiciona pelo próprio painel.
-- insert into public.admins_luau_fju (user_id, email, principal) select id, email, true from auth.users where email = 'EMAIL-DO-ADMIN';
