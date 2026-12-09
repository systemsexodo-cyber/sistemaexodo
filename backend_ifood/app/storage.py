"""Persistência local do backend (SQLite).

Escolhemos SQLite de propósito nesta primeira fase: o serviço sobe sem
dependência externa e o arquivo pode ser copiado/backupeado. Se a integração
crescer (várias lojas no mesmo servidor), o mesmo contrato pode ser migrado
para Postgres sem mexer nos endpoints.

A tabela ``pedidos`` guarda o payload bruto do iFood **e** a versão
normalizada. Assim o app pode importar o pedido sem precisar falar com o iFood,
e uma futura reconciliação consegue reprocessar o original.
"""

from __future__ import annotations

import json
import sqlite3
import threading
from datetime import datetime, timezone
from pathlib import Path
from typing import Any


def _agora() -> str:
    return datetime.now(timezone.utc).isoformat()


_SCHEMA = """
CREATE TABLE IF NOT EXISTS integracoes (
    empresa_id     TEXT PRIMARY KEY,
    merchant_id    TEXT NOT NULL,
    client_id      TEXT NOT NULL,
    client_secret  TEXT NOT NULL,
    ambiente       TEXT NOT NULL DEFAULT 'sandbox',
    auto_confirmar INTEGER NOT NULL DEFAULT 1,
    ativo          INTEGER NOT NULL DEFAULT 1,
    criado_em      TEXT NOT NULL,
    atualizado_em  TEXT NOT NULL
);

CREATE UNIQUE INDEX IF NOT EXISTS idx_integracoes_merchant
    ON integracoes (merchant_id);

CREATE TABLE IF NOT EXISTS pedidos (
    order_id         TEXT PRIMARY KEY,
    empresa_id       TEXT NOT NULL,
    merchant_id      TEXT NOT NULL,
    display_id       TEXT,
    situacao         TEXT NOT NULL,
    normalizado_json TEXT NOT NULL,
    payload_json     TEXT NOT NULL,
    importado        INTEGER NOT NULL DEFAULT 0,
    criado_em        TEXT NOT NULL,
    atualizado_em    TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_pedidos_empresa_situacao
    ON pedidos (empresa_id, situacao);

CREATE TABLE IF NOT EXISTS eventos (
    event_id    TEXT PRIMARY KEY,
    order_id    TEXT,
    codigo      TEXT,
    merchant_id TEXT,
    recebido_em TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS meta (
    chave TEXT PRIMARY KEY,
    valor TEXT
);
"""


class Storage:
    """Acesso thread-safe ao SQLite do serviço."""

    def __init__(self, caminho: str | Path):
        self.caminho = Path(caminho)
        self.caminho.parent.mkdir(parents=True, exist_ok=True)
        self._lock = threading.RLock()
        self._conn = sqlite3.connect(str(self.caminho), check_same_thread=False)
        self._conn.row_factory = sqlite3.Row
        with self._lock:
            self._conn.executescript(_SCHEMA)
            self._conn.commit()

    # ── integrações ──────────────────────────────────────────────────────────

    def salvar_integracao(
        self,
        *,
        empresa_id: str,
        merchant_id: str,
        client_id: str,
        client_secret: str,
        ambiente: str = "sandbox",
        auto_confirmar: bool = True,
        ativo: bool = True,
    ) -> dict[str, Any]:
        agora = _agora()
        with self._lock:
            self._conn.execute(
                """
                INSERT INTO integracoes
                    (empresa_id, merchant_id, client_id, client_secret,
                     ambiente, auto_confirmar, ativo, criado_em, atualizado_em)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(empresa_id) DO UPDATE SET
                    merchant_id    = excluded.merchant_id,
                    client_id      = excluded.client_id,
                    client_secret  = excluded.client_secret,
                    ambiente       = excluded.ambiente,
                    auto_confirmar = excluded.auto_confirmar,
                    ativo          = excluded.ativo,
                    atualizado_em  = excluded.atualizado_em
                """,
                (
                    empresa_id,
                    merchant_id,
                    client_id,
                    client_secret,
                    ambiente,
                    1 if auto_confirmar else 0,
                    1 if ativo else 0,
                    agora,
                    agora,
                ),
            )
            self._conn.commit()
        return self.obter_integracao(empresa_id)  # type: ignore[return-value]

    def listar_integracoes(self, somente_ativas: bool = False) -> list[dict[str, Any]]:
        sql = "SELECT * FROM integracoes"
        if somente_ativas:
            sql += " WHERE ativo = 1"
        sql += " ORDER BY empresa_id"
        with self._lock:
            linhas = self._conn.execute(sql).fetchall()
        return [self._integracao_para_dict(linha) for linha in linhas]

    def obter_integracao(self, empresa_id: str) -> dict[str, Any] | None:
        with self._lock:
            linha = self._conn.execute(
                "SELECT * FROM integracoes WHERE empresa_id = ?", (empresa_id,)
            ).fetchone()
        return self._integracao_para_dict(linha) if linha else None

    def obter_integracao_por_merchant(self, merchant_id: str) -> dict[str, Any] | None:
        with self._lock:
            linha = self._conn.execute(
                "SELECT * FROM integracoes WHERE merchant_id = ?", (merchant_id,)
            ).fetchone()
        return self._integracao_para_dict(linha) if linha else None

    def remover_integracao(self, empresa_id: str) -> bool:
        with self._lock:
            cur = self._conn.execute(
                "DELETE FROM integracoes WHERE empresa_id = ?", (empresa_id,)
            )
            self._conn.commit()
        return cur.rowcount > 0

    @staticmethod
    def _integracao_para_dict(linha: sqlite3.Row) -> dict[str, Any]:
        dados = dict(linha)
        dados["auto_confirmar"] = bool(dados.get("auto_confirmar"))
        dados["ativo"] = bool(dados.get("ativo"))
        return dados

    # ── pedidos ──────────────────────────────────────────────────────────────

    def salvar_pedido(
        self,
        *,
        order_id: str,
        empresa_id: str,
        merchant_id: str,
        display_id: str | None,
        situacao: str,
        normalizado: dict[str, Any],
        payload: dict[str, Any],
    ) -> dict[str, Any]:
        agora = _agora()
        with self._lock:
            existente = self._conn.execute(
                "SELECT criado_em FROM pedidos WHERE order_id = ?", (order_id,)
            ).fetchone()
            criado_em = existente["criado_em"] if existente else agora
            self._conn.execute(
                """
                INSERT INTO pedidos
                    (order_id, empresa_id, merchant_id, display_id, situacao,
                     normalizado_json, payload_json, criado_em, atualizado_em)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(order_id) DO UPDATE SET
                    empresa_id       = excluded.empresa_id,
                    merchant_id      = excluded.merchant_id,
                    display_id       = excluded.display_id,
                    situacao         = excluded.situacao,
                    normalizado_json = excluded.normalizado_json,
                    payload_json     = excluded.payload_json,
                    atualizado_em    = excluded.atualizado_em
                """,
                (
                    order_id,
                    empresa_id,
                    merchant_id,
                    display_id,
                    situacao,
                    json.dumps(normalizado, ensure_ascii=False),
                    json.dumps(payload, ensure_ascii=False),
                    criado_em,
                    agora,
                ),
            )
            self._conn.commit()
        return self.obter_pedido(order_id)  # type: ignore[return-value]

    def obter_pedido(self, order_id: str) -> dict[str, Any] | None:
        with self._lock:
            linha = self._conn.execute(
                "SELECT * FROM pedidos WHERE order_id = ?", (order_id,)
            ).fetchone()
        return self._pedido_para_dict(linha) if linha else None

    def listar_pedidos(
        self,
        *,
        empresa_id: str | None = None,
        situacao: str | None = None,
        limite: int = 100,
    ) -> list[dict[str, Any]]:
        sql = "SELECT * FROM pedidos WHERE 1=1"
        args: list[Any] = []
        if empresa_id:
            sql += " AND empresa_id = ?"
            args.append(empresa_id)
        if situacao and situacao.lower() != "todos":
            sql += " AND situacao = ?"
            args.append(situacao.lower())
        sql += " ORDER BY criado_em DESC LIMIT ?"
        args.append(max(1, min(int(limite), 500)))
        with self._lock:
            linhas = self._conn.execute(sql, args).fetchall()
        return [self._pedido_para_dict(linha) for linha in linhas]

    def atualizar_situacao(self, order_id: str, situacao: str) -> dict[str, Any] | None:
        agora = _agora()
        with self._lock:
            self._conn.execute(
                "UPDATE pedidos SET situacao = ?, atualizado_em = ? WHERE order_id = ?",
                (situacao, agora, order_id),
            )
            self._conn.commit()
        return self.obter_pedido(order_id)

    def marcar_importado(self, order_id: str, importado: bool = True) -> None:
        with self._lock:
            self._conn.execute(
                "UPDATE pedidos SET importado = ?, atualizado_em = ? WHERE order_id = ?",
                (1 if importado else 0, _agora(), order_id),
            )
            self._conn.commit()

    @staticmethod
    def _pedido_para_dict(linha: sqlite3.Row) -> dict[str, Any]:
        dados = dict(linha)
        dados["normalizado"] = json.loads(dados.pop("normalizado_json"))
        dados["payload"] = json.loads(dados.pop("payload_json"))
        dados["importado"] = bool(dados.get("importado"))
        return dados

    def contar_por_situacao(self, empresa_id: str | None = None) -> dict[str, int]:
        sql = "SELECT situacao, COUNT(*) AS total FROM pedidos"
        args: list[Any] = []
        if empresa_id:
            sql += " WHERE empresa_id = ?"
            args.append(empresa_id)
        sql += " GROUP BY situacao"
        with self._lock:
            linhas = self._conn.execute(sql, args).fetchall()
        return {linha["situacao"]: linha["total"] for linha in linhas}

    # ── eventos (idempotência) ───────────────────────────────────────────────

    def marcar_evento(
        self,
        *,
        event_id: str,
        order_id: str | None,
        codigo: str | None,
        merchant_id: str | None,
    ) -> bool:
        """Registra um evento. Retorna ``False`` se ele já tinha sido visto."""
        with self._lock:
            cur = self._conn.execute(
                """
                INSERT OR IGNORE INTO eventos
                    (event_id, order_id, codigo, merchant_id, recebido_em)
                VALUES (?, ?, ?, ?, ?)
                """,
                (event_id, order_id, codigo, merchant_id, _agora()),
            )
            self._conn.commit()
        return cur.rowcount > 0

    # ── meta ─────────────────────────────────────────────────────────────────

    def set_meta(self, chave: str, valor: str) -> None:
        with self._lock:
            self._conn.execute(
                """
                INSERT INTO meta (chave, valor) VALUES (?, ?)
                ON CONFLICT(chave) DO UPDATE SET valor = excluded.valor
                """,
                (chave, valor),
            )
            self._conn.commit()

    def get_meta(self, chave: str) -> str | None:
        with self._lock:
            linha = self._conn.execute(
                "SELECT valor FROM meta WHERE chave = ?", (chave,)
            ).fetchone()
        return linha["valor"] if linha else None

    def fechar(self) -> None:
        with self._lock:
            self._conn.close()
