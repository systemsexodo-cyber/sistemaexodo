-- ============================================================
-- 026 — COLUNAS DE VITRINE (LOJA ONLINE) NA TABELA produtos
-- ============================================================
-- Problema: o "Restaurar Nuvem" (enviar dados locais → nuvem) falhava com
--   PostgrestException(code: PGRST204):
--   "Could not find the 'dias_semana_loja' column of 'produtos'
--    in the schema cache"
-- porque o app envia o Produto.toMap() completo, mas a tabela `produtos` da
-- nuvem foi criada antes dos campos de vitrine da loja online.
--
-- Solução: criar as colunas que faltam (idempotente — pode rodar quantas vezes
-- quiser). Enquanto elas não existirem, o app descarta a coluna no upsert para
-- não perder o produto inteiro, mas a configuração da vitrine não sincroniza.
--
-- Rodar em: Neon (banco da nuvem) e, se o mesmo banco for usado no servidor
-- da loja, também nele.

ALTER TABLE public.produtos ADD COLUMN IF NOT EXISTS exibir_na_loja BOOLEAN DEFAULT true;
ALTER TABLE public.produtos ADD COLUMN IF NOT EXISTS em_destaque BOOLEAN DEFAULT false;
ALTER TABLE public.produtos ADD COLUMN IF NOT EXISTS loja_inicio TIMESTAMPTZ;
ALTER TABLE public.produtos ADD COLUMN IF NOT EXISTS loja_fim TIMESTAMPTZ;
ALTER TABLE public.produtos ADD COLUMN IF NOT EXISTS dias_semana_loja JSONB DEFAULT '[]'::jsonb;
ALTER TABLE public.produtos ADD COLUMN IF NOT EXISTS fotos_urls JSONB DEFAULT '[]'::jsonb;
ALTER TABLE public.produtos ADD COLUMN IF NOT EXISTS foto_principal_url TEXT DEFAULT '';
ALTER TABLE public.produtos ADD COLUMN IF NOT EXISTS descricao_ecommerce TEXT DEFAULT '';
ALTER TABLE public.produtos ADD COLUMN IF NOT EXISTS peso_gramas NUMERIC(15,3);
ALTER TABLE public.produtos ADD COLUMN IF NOT EXISTS altura_cm NUMERIC(15,2);
ALTER TABLE public.produtos ADD COLUMN IF NOT EXISTS largura_cm NUMERIC(15,2);
ALTER TABLE public.produtos ADD COLUMN IF NOT EXISTS profundidade_cm NUMERIC(15,2);
ALTER TABLE public.produtos ADD COLUMN IF NOT EXISTS tags JSONB DEFAULT '[]'::jsonb;
ALTER TABLE public.produtos ADD COLUMN IF NOT EXISTS variacoes JSONB DEFAULT '[]'::jsonb;
ALTER TABLE public.produtos ADD COLUMN IF NOT EXISTS tem_variacoes BOOLEAN DEFAULT false;
ALTER TABLE public.produtos ADD COLUMN IF NOT EXISTS adicionais JSONB DEFAULT '[]'::jsonb;
ALTER TABLE public.produtos ADD COLUMN IF NOT EXISTS tem_adicionais BOOLEAN DEFAULT false;

-- O PostgREST/Data API mantém um cache do schema; sem recarregar, ele continua
-- respondendo PGRST204 mesmo com a coluna já criada (no Neon o cache expira
-- sozinho em segundos, este comando só força quando existir a função).
DO $$
BEGIN
    PERFORM pg_notify('pgrst', 'reload schema');
EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'pg_notify(pgrst) indisponível neste banco — ignorando.';
END$$;

-- Conferência: lista as colunas de vitrine que existem agora.
SELECT column_name, data_type
FROM information_schema.columns
WHERE table_schema = 'public'
  AND table_name = 'produtos'
  AND column_name IN (
    'exibir_na_loja', 'em_destaque', 'loja_inicio', 'loja_fim',
    'dias_semana_loja', 'fotos_urls', 'foto_principal_url',
    'descricao_ecommerce', 'peso_gramas', 'altura_cm', 'largura_cm',
    'profundidade_cm', 'tags', 'variacoes', 'tem_variacoes',
    'adicionais', 'tem_adicionais'
  )
ORDER BY column_name;
