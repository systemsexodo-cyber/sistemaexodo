-- ============================================================
-- 024 — PEDIDOS DE RENOVAÇÃO DA LICENÇA (só NUVEM / Supabase)
-- ============================================================
-- Quando a licença de instalação vence, o cliente toca em "Solicitar
-- renovação" na tela de ativação. Se a mensalidade já estiver paga, a função
-- `licenca-instalacao` renova na hora; se não, grava o pedido nesta tabela
-- para o suporte liberar aquele computador.
--
-- A liberação é UM código curto (EXO-OFF-XXXXXX-XXXXXX) preso ao
-- `machine_id`: só o computador que pediu consegue aplicá-lo. O app busca o
-- código ao tocar de novo no botão e o aplica sozinho.
--
-- Quem lê/grava é a edge function `licenca-instalacao` (service_role) e o
-- utilitário `tools/licencas/atender_renovacoes.js`. O app nunca acessa a
-- tabela: RLS ligado e sem policy.
--
-- Guarda de banco local, igual às migrações 020/021. Idempotente.
-- ============================================================

DO $guard$
BEGIN
    IF to_regclass('auth.users') IS NULL
       OR NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated') THEN
        RAISE NOTICE '[024] auth/authenticated ausente (banco local) — pulando pedidos de renovação.';
        RETURN;
    END IF;

    EXECUTE $sql$
        CREATE TABLE IF NOT EXISTS public.licencas_renovacao_pedidos (
            machine_id         text PRIMARY KEY,
            machine_name       text NOT NULL DEFAULT '',
            empresa_id         text,
            license_expira_em  timestamptz,
            status             text NOT NULL DEFAULT 'pendente',
            codigo             text,
            codigo_expira_em   timestamptz,
            pedidos            integer NOT NULL DEFAULT 1,
            criado_em          timestamptz NOT NULL DEFAULT now(),
            atualizado_em      timestamptz NOT NULL DEFAULT now(),
            liberado_em        timestamptz
        );
    $sql$;

    EXECUTE $sql$
        COMMENT ON TABLE public.licencas_renovacao_pedidos IS
          'Pedido de renovacao feito pelo cliente na tela de ativacao. A liberacao e um codigo curto preso ao machine_id.';
    $sql$;

    EXECUTE $sql$
        COMMENT ON COLUMN public.licencas_renovacao_pedidos.status IS
          'pendente = aguardando o suporte; liberado = codigo gerado para esta maquina.'
    $sql$;

    EXECUTE $sql$
        CREATE INDEX IF NOT EXISTS licencas_renovacao_pedidos_status_idx
          ON public.licencas_renovacao_pedidos (status, atualizado_em DESC)
    $sql$;

    EXECUTE 'ALTER TABLE public.licencas_renovacao_pedidos ENABLE ROW LEVEL SECURITY';
    EXECUTE 'REVOKE ALL ON TABLE public.licencas_renovacao_pedidos FROM anon, authenticated';
END
$guard$;
