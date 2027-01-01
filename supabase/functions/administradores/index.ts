// Painel do Luau FJU: adicionar, listar e remover administradores.
// Roda no servidor do Supabase porque usa a chave secreta, que nunca pode ir para a página.
import { createClient, isAuthSessionMissingError } from "npm:@supabase/supabase-js@2";

const URL_BANCO = Deno.env.get("SUPABASE_URL")!;
const chave = (novas: string, antiga: string) =>
  JSON.parse(Deno.env.get(novas) || "{}").default || Deno.env.get(antiga)!;
const SECRETA = chave("SUPABASE_SECRET_KEYS", "SUPABASE_SERVICE_ROLE_KEY");
const PUBLICA = chave("SUPABASE_PUBLISHABLE_KEYS", "SUPABASE_ANON_KEY");
const SEM_SESSAO = { auth: { persistSession: false, autoRefreshToken: false } };
const TABELA = "admins_luau_fju";

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const responder = (corpo: unknown, status = 200) =>
  new Response(JSON.stringify(corpo), {
    status,
    headers: { ...CORS, "Content-Type": "application/json", "Cache-Control": "no-store" },
  });

class Aviso extends Error {
  constructor(mensagem: string, public status = 400) { super(mensagem); }
}

// Sem 0/O, 1/l/I, para não confundir na hora de digitar
function gerarSenha() {
  const letras = "abcdefghjkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ";
  const numeros = "23456789";
  const sortear = (fonte: string) => {
    const teto = 256 - (256 % fonte.length);
    let b: number;
    do b = crypto.getRandomValues(new Uint8Array(1))[0]; while (b >= teto);
    return fonte[b % fonte.length];
  };
  const grupo = (fonte: string) => Array.from({ length: 4 }, () => sortear(fonte)).join("");
  return `${grupo(letras)}-${grupo(numeros)}-${grupo(letras)}`;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  try {
    if (req.method !== "POST") throw new Aviso("Método não aceito.", 405);
    const admin = createClient(URL_BANCO, SECRETA, SEM_SESSAO);

    // Quem está chamando? Confere o login e a lista de administradores
    const token = (req.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "");
    const { data: login } = token ? await admin.auth.getUser(token) : { data: null };
    const usuario = login?.user;
    if (!usuario) throw new Aviso("Entre no painel de novo.", 401);
    const { data: eu, error: erroEu } = await admin.from(TABELA).select("*").eq("user_id", usuario.id).maybeSingle();
    if (erroEu) throw erroEu;
    if (!eu) throw new Aviso("Você não tem acesso ao painel.", 403);

    const pedido = await req.json().catch(() => null);
    const acao = pedido?.acao;

    // Primeiro acesso: a própria pessoa troca a senha provisória
    if (acao === "trocar_senha") {
      if (!eu.senha_provisoria) throw new Aviso("Sua senha já foi trocada.");
      const nova = String(pedido.senha ?? "");
      if (nova.length < 8 || nova.length > 72 || !/\p{L}/u.test(nova) || !/\d/.test(nova)) {
        throw new Aviso("Use pelo menos 8 caracteres, com letras e números.");
      }
      const teste = await createClient(URL_BANCO, PUBLICA, SEM_SESSAO)
        .auth.signInWithPassword({ email: usuario.email!, password: nova });
      if (!teste.error) throw new Aviso("Escolha uma senha diferente da provisória.");
      const { error } = await admin.auth.admin.updateUserById(usuario.id, { password: nova });
      if (error) throw error;
      // Derruba qualquer aparelho que tenha entrado com a senha provisória
      const { error: erroSair } = await admin.auth.admin.signOut(token, "global");
      // O Supabase já encerra as sessões ao trocar a senha; aí não há mais o que derrubar
      if (erroSair && !isAuthSessionMissingError(erroSair)) throw erroSair;
      const { error: erroMarca } = await admin.from(TABELA).update({ senha_provisoria: false }).eq("user_id", usuario.id);
      if (erroMarca) throw erroMarca;
      return responder({ ok: true });
    }

    // Daqui para baixo, só o administrador principal
    if (!eu.principal || eu.senha_provisoria) {
      throw new Aviso("Só o administrador principal pode fazer isso.", 403);
    }

    if (acao === "listar") {
      const { data, error } = await admin.from(TABELA)
        .select("user_id,email,principal,senha_provisoria")
        .order("principal", { ascending: false }).order("email");
      if (error) throw error;
      return responder({ admins: data });
    }

    const criar = async (email: string) => {
      const senha = gerarSenha();
      const { data, error } = await admin.auth.admin.createUser({ email, password: senha, email_confirm: true });
      if (error?.code === "email_exists") throw new Aviso("Este e-mail já está cadastrado.", 409);
      if (error) throw error;
      const { error: erroLista } = await admin.from(TABELA)
        .insert({ user_id: data.user.id, email, senha_provisoria: true });
      if (erroLista) {
        await admin.auth.admin.deleteUser(data.user.id);
        throw erroLista;
      }
      return responder({ email, senha });
    };

    if (acao === "adicionar") {
      const email = String(pedido.email ?? "").trim().toLowerCase();
      if (email.length > 254 || !/^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/.test(email)) throw new Aviso("Confira o e-mail.");
      return await criar(email);
    }

    if (acao === "remover" || acao === "nova_senha") {
      const id = String(pedido.user_id ?? "");
      if (!/^[0-9a-f-]{36}$/i.test(id)) throw new Aviso("Administrador não encontrado.", 404);
      const { data: alvo, error } = await admin.from(TABELA).select("*").eq("user_id", id).maybeSingle();
      if (error) throw error;
      if (!alvo) throw new Aviso("Administrador não encontrado.", 404);
      if (alvo.principal) throw new Aviso("O administrador principal não pode ser alterado por aqui.");
      // Apagar o usuário também tira da lista e encerra o acesso na hora
      const { error: erroApagar } = await admin.auth.admin.deleteUser(id);
      if (erroApagar) throw erroApagar;
      return acao === "remover" ? responder({ ok: true }) : await criar(alvo.email);
    }

    throw new Aviso("Pedido desconhecido.");
  } catch (err) {
    if (err instanceof Aviso) return responder({ erro: err.message }, err.status);
    console.error(err);
    return responder({ erro: "Não deu certo agora. Tente de novo em instantes." }, 500);
  }
});
