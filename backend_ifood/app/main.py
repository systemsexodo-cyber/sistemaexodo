"""API HTTP do backend de integração iFood.

O app Flutter conversa apenas com estes endpoints. Toda a complexidade do
iFood (token, polling, ack, payload) fica encapsulada aqui.
"""

from __future__ import annotations

import hashlib
import hmac
import logging
import secrets
from contextlib import asynccontextmanager
from typing import Annotated, Any

from fastapi import APIRouter, Depends, FastAPI, Header, HTTPException, Request
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel, Field

from . import __version__
from .config import Settings
from .ifood_client import IfoodError
from .poller import ClientFactory, Poller
from .storage import Storage


log = logging.getLogger("ifood.api")


# ── modelos de entrada ───────────────────────────────────────────────────────


class IntegracaoEntrada(BaseModel):
    empresa_id: str = Field(default="default", min_length=1)
    merchant_id: str = Field(min_length=1)
    client_id: str = Field(min_length=1)
    client_secret: str = Field(min_length=1)
    ambiente: str = "sandbox"
    auto_confirmar: bool = True
    ativo: bool = True


class SincronizarEntrada(BaseModel):
    empresa_id: str | None = None


class CancelarEntrada(BaseModel):
    motivo: str = "Cancelado pelo Sistema Êxodo"
    cancel_code_id: str | None = None


class ImportadoEntrada(BaseModel):
    importado: bool = True


class TestarEntrada(BaseModel):
    empresa_id: str | None = None


# ── app factory ──────────────────────────────────────────────────────────────


def create_app(
    settings: Settings | None = None,
    *,
    client_factory: ClientFactory | None = None,
) -> FastAPI:
    settings = settings or Settings.carregar()
    storage = Storage(settings.db_path)
    poller = Poller(settings, storage, client_factory=client_factory)

    def _preparar_integracoes() -> None:
        if settings.mock:
            if not storage.listar_integracoes():
                storage.salvar_integracao(
                    empresa_id=settings.empresa_id,
                    merchant_id="mock-merchant",
                    client_id="mock",
                    client_secret="mock",
                    ambiente="mock",
                    auto_confirmar=True,
                )
            return

        if settings.tem_credenciais:
            storage.salvar_integracao(
                empresa_id=settings.empresa_id,
                merchant_id=settings.merchant_id,
                client_id=settings.client_id,
                client_secret=settings.client_secret,
                ambiente=settings.ambiente,
                auto_confirmar=settings.auto_confirmar,
            )

    @asynccontextmanager
    async def lifespan(_: FastAPI):
        _preparar_integracoes()
        ativas = storage.listar_integracoes(somente_ativas=True)
        if settings.poller_ativo and ativas:
            await poller.iniciar()
            log.info(
                "Polling iFood iniciado (%s integração(ões), a cada %ss).",
                len(ativas),
                settings.poll_interval,
            )
        yield
        await poller.parar()
        storage.fechar()

    app = FastAPI(
        title="Sistema Êxodo • Backend iFood",
        version=__version__,
        description=(
            "Backend dedicado da Merchant API do iFood para o Sistema Êxodo. "
            "Recebe pedidos, mantém o status e expõe ações para o app."
        ),
        lifespan=lifespan,
    )
    app.state.settings = settings
    app.state.storage = storage
    app.state.poller = poller

    app.add_middleware(
        CORSMiddleware,
        allow_origins=settings.cors_origins,
        allow_credentials=False,
        allow_methods=["*"],
        allow_headers=["*"],
    )

    # ── autenticação ─────────────────────────────────────────────────────────

    def verificar_api_key(
        x_api_key: Annotated[str | None, Header(alias="x-api-key")] = None,
    ) -> None:
        if settings.api_key and not secrets.compare_digest(
            x_api_key or "", settings.api_key
        ):
            raise HTTPException(status_code=401, detail="x-api-key inválida")

    def verificar_admin(
        x_admin_key: Annotated[str | None, Header(alias="x-admin-key")] = None,
        x_api_key: Annotated[str | None, Header(alias="x-api-key")] = None,
    ) -> None:
        chave = x_admin_key or x_api_key or ""
        esperado = settings.admin_key or settings.api_key
        if esperado and not secrets.compare_digest(chave, esperado):
            raise HTTPException(status_code=401, detail="Chave de administração inválida")

    # ── rotas públicas ───────────────────────────────────────────────────────

    @app.get("/")
    async def raiz() -> dict[str, Any]:
        return {
            "servico": "Sistema Êxodo • Backend iFood",
            "versao": __version__,
            "modo": "mock" if settings.mock else settings.ambiente,
            "docs": "/docs",
            "health": "/health",
        }

    @app.get("/health")
    async def health() -> dict[str, Any]:
        ativas = storage.listar_integracoes(somente_ativas=True)
        return {
            "ok": True,
            "versao": __version__,
            "mock": settings.mock,
            "integracoes_ativas": len(ativas),
            "poller_ativo": poller.rodando,
            "ultimo_poll": poller.ultimo_poll,
            "ultimo_erro": poller.ultimo_erro,
        }

    # ── rotas do app ─────────────────────────────────────────────────────────

    api = APIRouter(
        prefix="/api/ifood",
        tags=["iFood"],
        dependencies=[Depends(verificar_api_key)],
    )

    def _resumo_pedido(pedido: dict[str, Any], *, incluir_payload: bool = False) -> dict[str, Any]:
        dados = {
            "order_id": pedido["order_id"],
            "empresa_id": pedido["empresa_id"],
            "merchant_id": pedido["merchant_id"],
            "display_id": pedido.get("display_id"),
            "situacao": pedido["situacao"],
            "status_sugerido": pedido["normalizado"].get("status_sugerido"),
            "importado": pedido.get("importado", False),
            "criado_em": pedido["criado_em"],
            "atualizado_em": pedido["atualizado_em"],
            "pedido": pedido["normalizado"],
        }
        if incluir_payload:
            dados["payload"] = pedido["payload"]
        return dados

    @api.get("/status")
    async def status() -> dict[str, Any]:
        return {
            "ok": True,
            "mock": settings.mock,
            "poller_ativo": poller.rodando,
            "integracoes": poller.status(),
        }

    @api.get("/pedidos")
    async def listar_pedidos(
        empresa_id: str | None = None,
        situacao: str | None = None,
        limite: int = 100,
    ) -> dict[str, Any]:
        pedidos = storage.listar_pedidos(
            empresa_id=empresa_id, situacao=situacao, limite=limite
        )
        return {
            "ok": True,
            "total": len(pedidos),
            "pedidos": [_resumo_pedido(p) for p in pedidos],
        }

    @api.get("/pedidos/{order_id}")
    async def obter_pedido(order_id: str, incluir_payload: bool = False) -> dict[str, Any]:
        pedido = storage.obter_pedido(order_id)
        if pedido is None:
            raise HTTPException(status_code=404, detail="Pedido não encontrado")
        return {"ok": True, "pedido": _resumo_pedido(pedido, incluir_payload=incluir_payload)}

    @api.post("/pedidos/{order_id}/confirmar")
    async def confirmar_pedido(order_id: str) -> dict[str, Any]:
        return await _executar(order_id, "confirmar")

    @api.post("/pedidos/{order_id}/pronto")
    async def pronto_pedido(order_id: str) -> dict[str, Any]:
        return await _executar(order_id, "pronto")

    @api.post("/pedidos/{order_id}/despachar")
    async def despachar_pedido(order_id: str) -> dict[str, Any]:
        return await _executar(order_id, "despachar")

    @api.post("/pedidos/{order_id}/cancelar")
    async def cancelar_pedido(order_id: str, entrada: CancelarEntrada) -> dict[str, Any]:
        return await _executar(
            order_id,
            "cancelar",
            motivo=entrada.motivo,
            cancel_code_id=entrada.cancel_code_id,
        )

    @api.post("/pedidos/{order_id}/importado")
    async def marcar_importado(order_id: str, entrada: ImportadoEntrada) -> dict[str, Any]:
        pedido = storage.obter_pedido(order_id)
        if pedido is None:
            raise HTTPException(status_code=404, detail="Pedido não encontrado")
        storage.marcar_importado(order_id, entrada.importado)
        return {"ok": True, "order_id": order_id, "importado": entrada.importado}

    @api.get("/pedidos/{order_id}/motivos-cancelamento")
    async def motivos_cancelamento(order_id: str) -> dict[str, Any]:
        pedido = storage.obter_pedido(order_id)
        if pedido is None:
            raise HTTPException(status_code=404, detail="Pedido não encontrado")
        try:
            cliente, _ = poller._cliente_do_pedido(pedido)  # noqa: SLF001
            motivos = await cliente.motivos_cancelamento(order_id)
        except IfoodError as exc:
            raise _http_de_ifood(exc) from exc
        return {"ok": True, "motivos": motivos}

    @api.post("/sincronizar")
    async def sincronizar(entrada: SincronizarEntrada | None = None) -> dict[str, Any]:
        empresa_id = entrada.empresa_id if entrada else None
        if empresa_id:
            integracao = storage.obter_integracao(empresa_id)
            if integracao is None:
                raise HTTPException(status_code=404, detail="Integração não encontrada")
            resultado = [await poller.sincronizar_integracao(integracao, registrar_erro=True)]
        else:
            resultado = await poller.sincronizar_todas(registrar_erro=True)
        return {"ok": True, "resultado": resultado}

    async def _executar(
        order_id: str,
        acao: str,
        *,
        motivo: str | None = None,
        cancel_code_id: str | None = None,
    ) -> dict[str, Any]:
        try:
            pedido = await poller.executar_acao(
                order_id, acao, motivo=motivo, cancel_code_id=cancel_code_id
            )
        except IfoodError as exc:
            raise _http_de_ifood(exc) from exc
        return {"ok": True, "pedido": _resumo_pedido(pedido)}

    app.include_router(api)

    # ── administração ────────────────────────────────────────────────────────

    admin = APIRouter(
        prefix="/api/ifood",
        tags=["Admin"],
        dependencies=[Depends(verificar_admin)],
    )

    @admin.get("/integracoes")
    async def listar_integracoes() -> dict[str, Any]:
        integracoes = []
        for item in storage.listar_integracoes():
            integracoes.append(
                {
                    "empresa_id": item["empresa_id"],
                    "merchant_id": item["merchant_id"],
                    "ambiente": item["ambiente"],
                    "auto_confirmar": item["auto_confirmar"],
                    "ativo": item["ativo"],
                    "criado_em": item["criado_em"],
                    "atualizado_em": item["atualizado_em"],
                }
            )
        return {"ok": True, "integracoes": integracoes}

    @admin.post("/integracoes")
    async def salvar_integracao(entrada: IntegracaoEntrada) -> dict[str, Any]:
        storage.salvar_integracao(
            empresa_id=entrada.empresa_id,
            merchant_id=entrada.merchant_id,
            client_id=entrada.client_id,
            client_secret=entrada.client_secret,
            ambiente=entrada.ambiente,
            auto_confirmar=entrada.auto_confirmar,
            ativo=entrada.ativo,
        )
        if settings.poller_ativo:
            await poller.iniciar()
        return {"ok": True, "empresa_id": entrada.empresa_id}

    @admin.delete("/integracoes/{empresa_id}")
    async def remover_integracao(empresa_id: str) -> dict[str, Any]:
        removido = storage.remover_integracao(empresa_id)
        if not removido:
            raise HTTPException(status_code=404, detail="Integração não encontrada")
        return {"ok": True, "empresa_id": empresa_id}

    @admin.post("/integracoes/testar")
    async def testar_integracao(entrada: TestarEntrada | None = None) -> dict[str, Any]:
        empresa_id = entrada.empresa_id if entrada else None
        if empresa_id:
            integracoes = [storage.obter_integracao(empresa_id)]
            if integracoes[0] is None:
                raise HTTPException(status_code=404, detail="Integração não encontrada")
        else:
            integracoes = storage.listar_integracoes(somente_ativas=True)

        resultados = []
        for integracao in integracoes:
            assert integracao is not None
            try:
                cliente = poller.cliente(integracao)
                resultado = await cliente.testar_credenciais()
            except IfoodError as exc:
                resultado = {"ok": False, "erro": str(exc), "corpo": exc.corpo}
            resultados.append({"empresa_id": integracao["empresa_id"], **resultado})
        return {"ok": True, "resultados": resultados}

    @admin.get("/integracoes/merchants")
    async def listar_merchants(empresa_id: str | None = None) -> dict[str, Any]:
        """Descobre o ``merchantId`` das lojas ligadas às credenciais."""
        if empresa_id:
            integracao = storage.obter_integracao(empresa_id)
            if integracao is None:
                raise HTTPException(status_code=404, detail="Integração não encontrada")
            integracoes = [integracao]
        else:
            integracoes = storage.listar_integracoes(somente_ativas=True)

        resultados = []
        for integracao in integracoes:
            assert integracao is not None
            try:
                cliente = poller.cliente(integracao)
                merchants = await cliente.listar_merchants()
                resultado = {"ok": True, "merchants": merchants}
            except IfoodError as exc:
                resultado = {"ok": False, "erro": str(exc), "corpo": exc.corpo}
            resultados.append({"empresa_id": integracao["empresa_id"], **resultado})
        return {"ok": True, "resultados": resultados}

    app.include_router(admin)

    # ── webhook ──────────────────────────────────────────────────────────────

    @app.post("/webhook/ifood", tags=["Webhook"])
    async def webhook(request: Request) -> dict[str, Any]:
        corpo = await request.body()

        if settings.webhook_secret:
            assinatura = request.headers.get("x-ifood-signature") or request.headers.get(
                "x-hub-signature-256"
            )
            if not assinatura:
                raise HTTPException(
                    status_code=401, detail="Assinatura do webhook ausente"
                )
            esperado = hmac.new(
                settings.webhook_secret.encode(), corpo, hashlib.sha256
            ).hexdigest()
            recebido = assinatura.removeprefix("sha256=")
            if not hmac.compare_digest(esperado, recebido):
                raise HTTPException(status_code=401, detail="Assinatura inválida")

        try:
            dados = await request.json()
        except ValueError as exc:
            raise HTTPException(status_code=400, detail="JSON inválido") from exc

        if isinstance(dados, list):
            eventos = [e for e in dados if isinstance(e, dict)]
        elif isinstance(dados, dict):
            eventos = dados.get("events") or dados.get("eventos") or [dados]
        else:
            eventos = []
        eventos = [e for e in eventos if isinstance(e, dict)]

        if not eventos:
            return {"ok": True, "recebidos": 0}

        resultado = await poller.processar_eventos_externos(eventos)
        log.info(
            "Webhook iFood: %s evento(s), %s novo(s), %s erro(s).",
            resultado["eventos"],
            resultado["pedidos_novos"],
            len(resultado["erros"]),
        )
        return {"ok": True, "recebidos": len(eventos), "resultado": resultado}

    return app


def _http_de_ifood(exc: IfoodError) -> HTTPException:
    if exc.status_code in (400, 401, 403, 404, 422):
        return HTTPException(
            status_code=exc.status_code,
            detail=f"{exc} {exc.corpo or ''}".strip(),
        )
    return HTTPException(status_code=502, detail=f"Erro no iFood: {exc} {exc.corpo or ''}".strip())
