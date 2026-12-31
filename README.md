# Convite Luau FJU

- `/`: convite
- `/admin`: painel (login do Supabase)
- Endereço e chave pública do banco: no começo do script de `index.html` e de `admin.html`
- `schema.sql`: tabelas e regras do banco
- `extra/heic-to.js`: conversor de fotos HEIC (heic-to 1.6.7, licença LGPL-3.0, https://github.com/hoppergee/heic-to)
- `supabase/functions/administradores`: função do servidor que adiciona e remove administradores (publicada no Supabase, não na Vercel)
- `arte/protest.woff2`: fonte Protest Riot (licença SIL OFL 1.1)
- `arte/locais/`: faixa da tela 2 de cada estado (pixels 640 a 1230 da arte de 1080 x 1920). Mudou data ou local? Troque a faixa e também a lista LOCAIS no index.html
