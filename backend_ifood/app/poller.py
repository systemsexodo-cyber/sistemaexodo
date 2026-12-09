"""Orquestração da integração: polling, normalização e ações de status."""

from __future__ import annotations

import asyncio
import logging
from datetime import datetime, timezone
from typing import Any, Callable

from . import mapper
from .config import Settings
from .ifood_client import IfoodClient, IfoodError, criar_cliente
from .storage import Storage


log = logging.getLogger("ifood.poller")

ClientFactory = Callable[[dict[str, Any]], IfoodClient]


def _agora() -> str:
    return datetime.now(timezone.utc).isoformat()


class Poller:
    """Mantém um cliente por empresa e processa os eventos em background."""

    def __init__(
        self,
        settings: Settings,
        storage: Storage,
        *,
        client_factory: ClientFactory | None = None,
    ):
        self.settings = settings
        self.storage = storage
        self._client_factory = client_factory or (
            lambda integracao: criar_cliente(integracao, settings)
        )
        self._clientes: dict[str, tuple[tuple[Any, ...], IfoodClient]] = {}
        self._lock = asyncio.Lock()
        self._task: asyncio.Task[None] | None = None
        self._parar = asyncio.Event()
        self.ultimo_poll: str | None = None
        self.ultimo_erro: str | None = None

    # ── clientes ─────────────────────────────────────────────────────────────

    @staticmethod
    def _assinatura(integracao: dict[str, Any]) -> tuple[Any, ...]:
        return (
            integracao.get("merchant_id"),
            integracao.get("client_id"),
            integracao.get("client_secret"),
            integracao.get("ambiente"),
        )

    def cliente(self, integracao: dict[str, Any]) -> IfoodClient:
        empresa_id = integracao["empresa_id"]
        assinatura = self._assinatura(integracao)
        atual = self._clientes.get(empresa_id)
        if atual and atual[0] == assinatura:
            return atual[1]

        if atual:
            # A configuração mudou: descarta o cliente antigo (token/socket).
            try:
                asyncio.get_running_loop().create_task(atual[1].aclose())
            except RuntimeError:  # pragma: no cover - sem loop ativo
                pass

        cliente = self._client_factory(integracao)
        self._clientes[empresa_id] = (assinatura, cliente)
        return cliente

    async def fechar_clientes(self) -> None:
        for _, cliente in self._clientes.values():
            await cliente.aclose()
        self._clientes.clear()

    # ── ciclo de vida ────────────────────────────────────────────────────────

    async def iniciar(self) -> None:
        if self._task and not self._task.done():
            return
        self._parar.clear()
        self._task = asyncio.create_task(self._loop(), name="ifood-poller")

    @property
    def rodando(self) -> bool:
        return bool(self._task and not self._task.done())

    async def parar(self) -> None:
        self._parar.set()
        if self._task:
            try:
                await asyncio.wait_for(self._task, timeout=5)
            except (asyncio.TimeoutError, asyncio.CancelledError):
                self._task.cancel()
            self._task = None
        await self.fechar_clientes()

    async def _loop(self) -> None:
        while not self._parar.is_set():
            try:
                await self.sincronizar_todas(registrar_erro=True)
            except Exception as exc:  # pragma: no cover - rede de segurança
                self.ultimo_erro = str(exc)
                log.exception("Falha no ciclo de polling: %s", exc)
            try:
                await asyncio.wait_for(
                    self._parar.wait(), timeout=self.settings.poll_interval
                )
            except asyncio.TimeoutError:
                pass

    # ── sincronização ────────────────────────────────────────────────────────

    async def sincronizar_todas(
        self, *, registrar_erro: bool = False
    ) -> list[dict[str, Any]]:
        integracoes = self.storage.listar_integracoes(somente_ativas=True)
        resultados = []
        for integracao in integracoes:
            resultados.append(
                await self.sincronizar_integracao(
                    integracao, registrar_erro=registrar_erro
                )
            )
        return resultados

    async def sincronizar_integracao(
        self, integracao: dict[str, Any], *, registrar_erro: bool = False
    ) -> dict[str, Any]:
        async with self._lock:
            empresa_id = integracao["empresa_id"]
            cliente = self.cliente(integracao)
            resumo: dict[str, Any] = {
                "empresa_id": empresa_id,
                "eventos": 0,
                "pedidos_novos": 0,
                "pedidos_atualizados": 0,
                "erros": [],
            }
            try:
                eventos = await cliente.poll_events()
            except IfoodError as exc:
                mensagem = f"Polling falhou: {exc}"
                resumo["erros"].append(mensagem)
                self.ultimo_erro = mensagem
                if registrar_erro:
                    self.storage.set_meta(f"erro:{empresa_id}", f"{_agora()} {mensagem}")
                return resumo

            resumo["eventos"] = len(eventos)
            ack: list[dict[str, Any]] = []

            for evento in eventos:
                try:
                    await self._processar_evento(integracao, cliente, evento, resumo)
                    ack.append(evento)
                except IfoodError as exc:
                    mensagem = (
                        f"Evento {evento.get('code') or evento.get('fullCode')} "
                        f"({evento.get('orderId')}) falhou: {exc}"
                    )
                    resumo["erros"].append(mensagem)
                    log.warning(mensagem)
                    if registrar_erro:
                        self.storage.set_meta(
                            f"erro:{empresa_id}", f"{_agora()} {mensagem}"
                        )
                except Exception as exc:  # pragma: no cover - defensivo
                    mensagem = f"Evento inesperado: {exc}"
                    resumo["erros"].append(mensagem)
                    log.exception(mensagem)

            if ack:
                try:
                    await cliente.ack_events(ack)
                except IfoodError as exc:
                    mensagem = f"Ack falhou: {exc}"
                    resumo["erros"].append(mensagem)
                    log.warning(mensagem)

            agora = _agora()
            self.ultimo_poll = agora
            self.storage.set_meta(f"ultimo_poll:{empresa_id}", agora)
            if resumo["erros"]:
                self.storage.set_meta(
                    f"erro:{empresa_id}", f"{agora} {'; '.join(resumo['erros'])}"
                )
            else:
                self.storage.set_meta(f"erro:{empresa_id}", "")
            return resumo

    async def _processar_evento(
        self,
        integracao: dict[str, Any],
        cliente: IfoodClient,
        evento: dict[str, Any],
        resumo: dict[str, Any],
    ) -> None:
        event_id = str(evento.get("id") or "").strip()
        if not event_id:
            return

        order_id = str(evento.get("orderId") or "").strip()
        codigo = evento.get("code") or evento.get("fullCode")
        merchant_id = evento.get("merchantId") or integracao["merchant_id"]

        # Idempotência: evento repetido (polling sem ack, retry do webhook) não
        # pode gerar pedido duplicado nem re-confirmar o pedido no iFood.
        novo = self.storage.marcar_evento(
            event_id=event_id,
            order_id=order_id or None,
            codigo=str(codigo) if codigo else None,
            merchant_id=str(merchant_id) if merchant_id else None,
        )
        if not novo:
            return

        situacao = mapper.situacao_de_evento(
            evento.get("code"), evento.get("fullCode")
        )

        # Evento sem pedido (ex.: avaliação) ou sem mudança de estado: nada a
        # fazer além de registrar.
        if not order_id:
            return

        existente = self.storage.obter_pedido(order_id)
        if situacao is None and existente is not None:
            return
        if situacao is None:
            situacao = mapper.PENDENTE

        payload = await cliente.obter_pedido(order_id)
        if not payload:
            raise IfoodError("Pedido vazio retornado pelo iFood")

        normalizado = mapper.normalizar_pedido(
            payload,
            empresa_id=integracao["empresa_id"],
            situacao=situacao,
        )
        self.storage.salvar_pedido(
            order_id=order_id,
            empresa_id=integracao["empresa_id"],
            merchant_id=str(merchant_id or integracao["merchant_id"]),
            display_id=normalizado.get("display_id"),
            situacao=situacao,
            normalizado=normalizado,
            payload=payload,
        )
        if existente is None:
            resumo["pedidos_novos"] += 1
        else:
            resumo["pedidos_atualizados"] += 1

        # Auto-confirmação: reduz o risco de estourar o prazo de aceite do
        # iFood. Pode ser desligada por integração (auto_confirmar=false).
        if situacao == mapper.PENDENTE and integracao.get("auto_confirmar", True):
            await cliente.confirmar(order_id)
            situacao = mapper.CONFIRMADO
            normalizado["situacao"] = situacao
            normalizado["status_sugerido"] = mapper.status_local(situacao)
            self.storage.salvar_pedido(
                order_id=order_id,
                empresa_id=integracao["empresa_id"],
                merchant_id=str(merchant_id or integracao["merchant_id"]),
                display_id=normalizado.get("display_id"),
                situacao=situacao,
                normalizado=normalizado,
                payload=payload,
            )
            log.info("Pedido %s confirmado automaticamente.", order_id)

    async def processar_eventos_externos(
        self, eventos: list[dict[str, Any]]
    ) -> dict[str, Any]:
        """Processa eventos recebidos por webhook (sem polling).

        Cada evento traz o ``merchantId``; quando ele não vem, usamos a única
        integração ativa (caso comum de uma loja por instalação).
        """
        resumo: dict[str, Any] = {
            "eventos": len(eventos),
            "pedidos_novos": 0,
            "pedidos_atualizados": 0,
            "erros": [],
        }
        integracoes = {
            i["merchant_id"]: i
            for i in self.storage.listar_integracoes(somente_ativas=True)
        }
        unica = next(iter(integracoes.values())) if len(integracoes) == 1 else None

        async with self._lock:
            for indice, evento in enumerate(eventos):
                if not evento.get("id"):
                    # Webhook pode vir sem id; geramos uma chave determinística
                    # para manter a idempotência.
                    evento["id"] = (
                        "webhook:"
                        f"{evento.get('orderId') or 'sem-pedido'}:"
                        f"{evento.get('code') or evento.get('fullCode') or 'evento'}:"
                        f"{evento.get('createdAt') or indice}"
                    )
                merchant_id = evento.get("merchantId") or (
                    unica["merchant_id"] if unica else None
                )
                integracao = integracoes.get(merchant_id)
                if integracao is None and unica is not None:
                    integracao = unica
                if integracao is None:
                    resumo["erros"].append(
                        f"Evento {evento.get('id')} sem integração para "
                        f"merchant {merchant_id}"
                    )
                    continue

                try:
                    cliente = self.cliente(integracao)
                    await self._processar_evento(integracao, cliente, evento, resumo)
                except IfoodError as exc:
                    resumo["erros"].append(f"Evento {evento.get('id')}: {exc}")
                except Exception as exc:  # pragma: no cover - defensivo
                    resumo["erros"].append(f"Evento {evento.get('id')}: {exc}")
                    log.exception("Falha ao processar webhook")

        return resumo

    # ── ações vindas do app ──────────────────────────────────────────────────

    def _cliente_do_pedido(self, pedido: dict[str, Any]) -> tuple[IfoodClient, dict[str, Any]]:
        integracao = self.storage.obter_integracao(pedido["empresa_id"])
        if integracao is None:
            integracao = self.storage.obter_integracao_por_merchant(
                pedido["merchant_id"]
            )
        if integracao is None:
            raise IfoodError(
                f"Integração iFood não encontrada para a empresa {pedido['empresa_id']}"
            )
        return self.cliente(integracao), integracao

    async def executar_acao(
        self,
        order_id: str,
        acao: str,
        *,
        motivo: str | None = None,
        cancel_code_id: str | None = None,
    ) -> dict[str, Any]:
        pedido = self.storage.obter_pedido(order_id)
        if pedido is None:
            raise IfoodError("Pedido não encontrado no backend", status_code=404)

        cliente, _ = self._cliente_do_pedido(pedido)
        acao = acao.strip().lower()

        if acao == "confirmar":
            await cliente.confirmar(order_id)
            nova = mapper.CONFIRMADO
        elif acao == "pronto":
            await cliente.pronto_para_retirada(order_id)
            nova = mapper.PRONTO
        elif acao == "despachar":
            await cliente.despachar(order_id)
            nova = mapper.DESPACHADO
        elif acao == "cancelar":
            await cliente.cancelar(
                order_id, motivo or "Cancelado pelo sistema Êxodo", cancel_code_id
            )
            nova = mapper.CANCELADO
        else:
            raise IfoodError(f"Ação desconhecida: {acao}", status_code=400)

        normalizado = dict(pedido["normalizado"])
        normalizado["situacao"] = nova
        normalizado["status_sugerido"] = mapper.status_local(nova)
        self.storage.salvar_pedido(
            order_id=order_id,
            empresa_id=pedido["empresa_id"],
            merchant_id=pedido["merchant_id"],
            display_id=pedido.get("display_id"),
            situacao=nova,
            normalizado=normalizado,
            payload=pedido["payload"],
        )
        return self.storage.obter_pedido(order_id) or pedido

    # ── status ───────────────────────────────────────────────────────────────

    def status(self) -> list[dict[str, Any]]:
        resultado = []
        for integracao in self.storage.listar_integracoes():
            empresa_id = integracao["empresa_id"]
            resultado.append(
                {
                    "empresa_id": empresa_id,
                    "merchant_id": integracao["merchant_id"],
                    "ambiente": integracao["ambiente"],
                    "ativo": integracao["ativo"],
                    "auto_confirmar": integracao["auto_confirmar"],
                    "ultimo_poll": self.storage.get_meta(f"ultimo_poll:{empresa_id}"),
                    "ultimo_erro": self.storage.get_meta(f"erro:{empresa_id}") or None,
                    "pedidos": self.storage.contar_por_situacao(empresa_id),
                }
            )
        return resultado
