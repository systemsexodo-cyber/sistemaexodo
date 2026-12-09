-- ============================================================
-- 025 - NFS-e VINCULADA AO SERVIÇO REALIZADO (local + nuvem)
-- ============================================================
-- A tela "Emitir NFS-e" grava a nota autorizada dentro da própria linha do
-- serviço, na coluna `nfse` (jsonb, no formato do modelo `Nfse`).
--
-- Por que é obrigatória: `ServicoRealizado.toMap()` sempre emite a chave
-- `nfse`. Sem a coluna, o PostgREST recusa o upsert inteiro (400 "column
-- ... does not exist") - a nota não era gravada E o serviço passava a não
-- sincronizar mais com a nuvem (o erro ficava na fila de sync em retry).
--
-- Idempotente: pode rodar quantas vezes quiser. Local + nuvem.
-- ============================================================

DO $$
BEGIN
    IF to_regclass('public.servicos_realizados') IS NULL THEN
        RAISE NOTICE '[025] servicos_realizados ausente - pulando coluna nfse.';
        RETURN;
    END IF;

    EXECUTE 'ALTER TABLE public.servicos_realizados ADD COLUMN IF NOT EXISTS nfse jsonb';

    COMMENT ON COLUMN public.servicos_realizados.nfse IS
        'NFS-e vinculada ao serviço (jsonb no formato do modelo Nfse).';
END $$;
