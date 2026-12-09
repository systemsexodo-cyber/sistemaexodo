"""Cliente da Merchant API do iFood.

Referências usadas (documentação oficial do Portal do Desenvolvedor iFood):

* Token: ``POST /authentication/v1.0/oauth/token`` (client_credentials)
* Eventos: ``GET  /events/v1.0/events:polling``
* Ack:     ``POST /events/v1.0/events/acknowledgment``
* Pedido:  ``GET  /order/v1.0/orders/{orderId}``
* Ações:   ``POST /order/v1.0/orders/{orderId}/confirm``
           ``POST /order/v1.0/orders/{orderId}/readyToPickup``
           ``POST /order/v1.0/orders/{orderId}/dispatch``
           ``POST /order/v1.0/orders/{orderId}/requestCancellation``

Em caso de dúvida de versão, o caminho fica centralizado nas constantes abaixo
para facilitar o ajuste quando o iFood publicar uma nova versão.
"""

from __future__ import annotations

import time
import uuid
from datetime import datetime, timedelta, timezone
from typing import Any

import httpx

from .config import Settings


AUTH_PATH = "/authentication/v1.0/oauth/token"
EVENTOS_PATH = "/events/v1.0/events:polling"
ACK_PATH = "/events/v1.0/events/acknowledgment"
PEDIDO_PATH = "/order/v1.0/orders/{order_id}"
CONFIRMAR_PATH = "/order/v1.0/orders/{order_id}/confirm"
PRONTO_PATH = "/order/v1.0/orders/{order_id}/readyToPickup"
DESPACHAR_PATH = "/order/v1.0/orders/{order_id}/dispatch"
CANCELAR_PATH = "/order/v1.0/orders/{order_id}/requestCancellation"
MOTIVOS_CANCELAMENTO_PATH = "/order/v1.0/orders/{order_id}/cancellationReasons"
MERCHANTS_PATH = "/merchant/v1.0/merchants"


class IfoodError(Exception):
    """Erro retornado pelo iFood ou falha de comunicação."""

    def __init__(
        self,
        mensagem: str,
        *,
        status_code: int | None = None,
        corpo: str | None = None,
        endpoint: str | None = None,
    ):
        super().__init__(mensagem)
        self.status_code = status_code
        self.corpo = corpo
        self.endpoint = endpoint

    def __str__(self) -> str:  # pragma: no cover - representação simples
        base = super().__str__()
        if self.status_code:
            return f"{base} (HTTP {self.status_code})"
        return base


class IfoodClient:
    """Cliente assíncrono de uma integração (empresa/merchant)."""

    def __init__(
        self,
        integracao: dict[str, Any],
        settings: Settings,
        *,
        transport: httpx.AsyncBaseTransport | None = None,
    ):
        self.empresa_id: str = integracao["empresa_id"]
        self.merchant_id: str = integracao["merchant_id"]
        self.client_id: str = integracao["client_id"]
        self.client_secret: str = integracao["client_secret"]
        self.ambiente: str = integracao.get("ambiente", "sandbox")
        self.auto_confirmar: bool = bool(integracao.get("auto_confirmar", True))

        self.base_url = settings.api_base.rstrip("/")
        self.timeout = settings.http_timeout

        self._transport = transport
        self._http: httpx.AsyncClient | None = None
        self._token: str | None = None
        self._token_expira_em: float = 0.0

    # ── infraestrutura ───────────────────────────────────────────────────────

    @property
    def http(self) -> httpx.AsyncClient:
        if self._http is None:
            kwargs: dict[str, Any] = {
                "base_url": self.base_url,
                "timeout": self.timeout,
            }
            if self._transport is not None:
                kwargs["transport"] = self._transport
            self._http = httpx.AsyncClient(**kwargs)
        return self._http

    async def aclose(self) -> None:
        if self._http is not None:
            await self._http.aclose()
            self._http = None

    def _token_valido(self) -> bool:
        return bool(self._token) and time.monotonic() < (self._token_expira_em - 60)

    async def _renovar_token(self) -> str:
        # O iFood usa nomes camelCase no corpo do OAuth. Alguns ambientes
        # antigos aceitam snake_case; tentamos os dois para ser resiliente.
        tentativas = [
            {
                "grantType": "client_credentials",
                "clientId": self.client_id,
                "clientSecret": self.client_secret,
            },
            {
                "grant_type": "client_credentials",
                "client_id": self.client_id,
                "client_secret": self.client_secret,
            },
        ]

        ultimo_erro: IfoodError | None = None
        for dados in tentativas:
            try:
                resposta = await self.http.post(
                    AUTH_PATH,
                    data=dados,
                    headers={"Content-Type": "application/x-www-form-urlencoded"},
                )
            except httpx.HTTPError as exc:
                raise IfoodError(
                    f"Falha ao conectar no iFood: {exc}", endpoint=AUTH_PATH
                ) from exc

            if resposta.status_code >= 400:
                ultimo_erro = IfoodError(
                    "Credenciais iFood recusadas",
                    status_code=resposta.status_code,
                    corpo=resposta.text[:800],
                    endpoint=AUTH_PATH,
                )
                continue

            try:
                corpo = resposta.json()
            except ValueError as exc:
                raise IfoodError(
                    "Resposta de token inválida do iFood",
                    status_code=resposta.status_code,
                    corpo=resposta.text[:800],
                    endpoint=AUTH_PATH,
                ) from exc

            token = corpo.get("accessToken") or corpo.get("access_token")
            if not token:
                raise IfoodError(
                    "Resposta de token sem accessToken",
                    status_code=resposta.status_code,
                    corpo=resposta.text[:800],
                    endpoint=AUTH_PATH,
                )

            expira = corpo.get("expiresIn") or corpo.get("expires_in") or 3600
            try:
                expira_seg = int(expira)
            except (TypeError, ValueError):
                expira_seg = 3600

            self._token = token
            self._token_expira_em = time.monotonic() + max(300, expira_seg)
            return token

        raise ultimo_erro or IfoodError(
            "Não foi possível obter token do iFood", endpoint=AUTH_PATH
        )

    async def garantir_token(self) -> str:
        if self._token_valido():
            return self._token  # type: ignore[return-value]
        return await self._renovar_token()

    async def _request(
        self,
        metodo: str,
        caminho: str,
        *,
        json: Any = None,
        params: dict[str, Any] | None = None,
        headers: dict[str, str] | None = None,
    ) -> Any:
        token = await self.garantir_token()
        cabecalhos = {"Authorization": f"Bearer {token}", "Accept": "application/json"}
        if headers:
            cabecalhos.update(headers)

        try:
            resposta = await self.http.request(
                metodo, caminho, json=json, params=params, headers=cabecalhos
            )
        except httpx.HTTPError as exc:
            raise IfoodError(
                f"Falha de comunicação com o iFood: {exc}", endpoint=caminho
            ) from exc

        # Token expirado/cancelado no meio do caminho: renova uma vez.
        if resposta.status_code == 401:
            self._token = None
            token = await self._renovar_token()
            cabecalhos["Authorization"] = f"Bearer {token}"
            try:
                resposta = await self.http.request(
                    metodo, caminho, json=json, params=params, headers=cabecalhos
                )
            except httpx.HTTPError as exc:
                raise IfoodError(
                    f"Falha de comunicação com o iFood: {exc}", endpoint=caminho
                ) from exc

        if resposta.status_code >= 400:
            raise IfoodError(
                "O iFood recusou a requisição",
                status_code=resposta.status_code,
                corpo=resposta.text[:1500],
                endpoint=caminho,
            )

        if resposta.status_code == 204 or not resposta.content:
            return None
        try:
            return resposta.json()
        except ValueError:
            return resposta.text

    # ── operações ────────────────────────────────────────────────────────────

    async def testar_credenciais(self) -> dict[str, Any]:
        token = await self._renovar_token()
        return {
            "ok": True,
            "merchant_id": self.merchant_id,
            "empresa_id": self.empresa_id,
            "ambiente": self.ambiente,
            "token_recebido": bool(token),
        }

    async def listar_merchants(self) -> list[dict[str, Any]]:
        """Lista as lojas às quais o token do app tem acesso.

        Útil para descobrir o ``merchantId`` da loja de teste logo após criar a
        conta no Portal do Desenvolvedor.
        """
        dados = await self._request("GET", MERCHANTS_PATH)
        if isinstance(dados, list):
            return [m for m in dados if isinstance(m, dict)]
        if isinstance(dados, dict):
            lojas = dados.get("merchants") or dados.get("data") or []
            return [m for m in lojas if isinstance(m, dict)]
        return []

    async def poll_events(self) -> list[dict[str, Any]]:
        dados = await self._request(
            "GET",
            EVENTOS_PATH,
            headers={"x-polling-merchants": self.merchant_id},
        )
        if dados is None:
            return []
        if isinstance(dados, dict):
            # Alguns ambientes devolvem {"events": [...]} em vez do array puro.
            dados = dados.get("events") or dados.get("eventos") or []
        return [e for e in dados if isinstance(e, dict)]

    async def ack_events(self, eventos: list[dict[str, Any]]) -> None:
        if not eventos:
            return
        corpo = [{"id": e.get("id")} for e in eventos if e.get("id")]
        if not corpo:
            return
        await self._request("POST", ACK_PATH, json=corpo)

    async def obter_pedido(self, order_id: str) -> dict[str, Any]:
        dados = await self._request("GET", PEDIDO_PATH.format(order_id=order_id))
        return dados if isinstance(dados, dict) else {}

    async def confirmar(self, order_id: str) -> None:
        await self._request("POST", CONFIRMAR_PATH.format(order_id=order_id), json={})

    async def pronto_para_retirada(self, order_id: str) -> None:
        await self._request("POST", PRONTO_PATH.format(order_id=order_id), json={})

    async def despachar(self, order_id: str) -> None:
        await self._request("POST", DESPACHAR_PATH.format(order_id=order_id), json={})

    async def cancelar(
        self, order_id: str, motivo: str, cancel_code_id: str | None = None
    ) -> None:
        corpo: dict[str, Any] = {"reason": motivo}
        if cancel_code_id:
            corpo["cancelCodeId"] = cancel_code_id
        await self._request(
            "POST", CANCELAR_PATH.format(order_id=order_id), json=corpo
        )

    async def motivos_cancelamento(self, order_id: str) -> list[dict[str, Any]]:
        dados = await self._request(
            "GET", MOTIVOS_CANCELAMENTO_PATH.format(order_id=order_id)
        )
        if isinstance(dados, list):
            return dados
        if isinstance(dados, dict):
            return dados.get("reasons") or dados.get("motivos") or []
        return []


class MockIfoodClient(IfoodClient):
    """Cliente de demonstração, usado enquanto não há credenciais do iFood.

    Ele implementa a mesma interface do cliente real, mas mantém os pedidos em
    memória. Serve para validar app, banco e fluxo de status antes da homologação.
    """

    def __init__(self, integracao: dict[str, Any], settings: Settings):
        super().__init__(integracao, settings)
        self._pedidos: dict[str, dict[str, Any]] = {}
        self._eventos_pendentes: list[dict[str, Any]] = []
        self._primeiro_poll = True

    async def aclose(self) -> None:  # pragma: no cover - sem socket
        return None

    async def garantir_token(self) -> str:
        return "mock-token"

    async def testar_credenciais(self) -> dict[str, Any]:
        return {
            "ok": True,
            "mock": True,
            "merchant_id": self.merchant_id,
            "empresa_id": self.empresa_id,
            "ambiente": "mock",
        }

    async def listar_merchants(self) -> list[dict[str, Any]]:
        return [
            {
                "id": self.merchant_id,
                "name": "Loja Demo",
                "corporateName": "Loja de Demonstração",
                "environment": "TEST",
            }
        ]

    def _criar_pedido_demo(self) -> dict[str, Any]:
        order_id = f"mock-{uuid.uuid4().hex[:12]}"
        agora = datetime.now(timezone.utc)
        pedido = {
            "id": order_id,
            "displayId": f"IFD-{len(self._pedidos) + 1001}",
            "merchant": {"id": self.merchant_id, "name": "Loja Demo"},
            "customer": {
                "id": "cliente-mock",
                "name": "Cliente de Demonstração",
                "phone": {"number": "5511999999999", "localizer": "5511999999999"},
                "documentNumber": "12345678909",
            },
            "items": [
                {
                    "id": "item-1",
                    "name": "Produto de Teste",
                    "quantity": 2,
                    "unitPrice": 12.5,
                    "totalPrice": 25.0,
                    "observations": "Sem cebola",
                    "options": [
                        {"name": "Bacon extra", "quantity": 1, "unitPrice": 3.0}
                    ],
                }
            ],
            "total": {
                "subTotal": 25.0,
                "deliveryFee": 5.0,
                "benefits": 0.0,
                "orderAmount": 30.0,
            },
            "payments": {
                "prepaid": 30.0,
                "pending": 0.0,
                "methods": [
                    {"method": "CREDIT", "type": "ONLINE", "value": 30.0, "brand": "VISA"}
                ],
            },
            "delivery": {
                "mode": "DELIVERY",
                "deliveryDateTime": (agora + timedelta(minutes=40)).isoformat(),
                "pickupCode": "",
                "deliveryAddress": {
                    "formattedAddress": "Rua das Flores, 123 - Centro, São Paulo/SP",
                    "address": {
                        "streetName": "Rua das Flores",
                        "streetNumber": "123",
                        "complement": "Apto 45",
                        "neighborhood": "Centro",
                        "city": "São Paulo",
                        "state": "SP",
                        "postalCode": "01001000",
                        "latitude": -23.5505,
                        "longitude": -46.6333,
                        "country": "BR",
                    },
                },
            },
            "orderType": "DELIVERY",
            "salesChannel": "IFOOD",
            "createdAt": agora.isoformat(),
            "orderTiming": "IMMEDIATE",
            "preparationStartDateTime": agora.isoformat(),
            "extraInfo": "Entregar na portaria",
        }
        self._pedidos[order_id] = pedido
        self._eventos_pendentes.append(
            {
                "id": f"evt-{uuid.uuid4().hex}",
                "code": "PLC",
                "fullCode": "PLACED",
                "orderId": order_id,
                "merchantId": self.merchant_id,
                "createdAt": agora.isoformat(),
            }
        )
        return pedido

    async def poll_events(self) -> list[dict[str, Any]]:
        if self._primeiro_poll or not self._pedidos:
            self._primeiro_poll = False
            if not self._pedidos:
                self._criar_pedido_demo()
        eventos = list(self._eventos_pendentes)
        self._eventos_pendentes.clear()
        return eventos

    async def ack_events(self, eventos: list[dict[str, Any]]) -> None:
        return None

    async def obter_pedido(self, order_id: str) -> dict[str, Any]:
        pedido = self._pedidos.get(order_id)
        if pedido is None:
            pedido = self._criar_pedido_demo()
            pedido["id"] = order_id
            self._pedidos[order_id] = pedido
        return pedido

    def _registrar_evento(self, order_id: str, codigo: str, full_code: str) -> None:
        self._eventos_pendentes.append(
            {
                "id": f"evt-{uuid.uuid4().hex}",
                "code": codigo,
                "fullCode": full_code,
                "orderId": order_id,
                "merchantId": self.merchant_id,
                "createdAt": datetime.now(timezone.utc).isoformat(),
            }
        )

    async def confirmar(self, order_id: str) -> None:
        self._registrar_evento(order_id, "CFM", "CONFIRMED")

    async def pronto_para_retirada(self, order_id: str) -> None:
        self._registrar_evento(order_id, "RTP", "READY_TO_PICKUP")

    async def despachar(self, order_id: str) -> None:
        self._registrar_evento(order_id, "DSP", "DISPATCHED")

    async def cancelar(
        self, order_id: str, motivo: str, cancel_code_id: str | None = None
    ) -> None:
        self._registrar_evento(order_id, "CAN", "CANCELLED")

    async def motivos_cancelamento(self, order_id: str) -> list[dict[str, Any]]:
        return [
            {"cancelCodeId": "501", "description": "Problemas internos da loja"},
            {"cancelCodeId": "502", "description": "Produto em falta"},
            {"cancelCodeId": "503", "description": "Loja fechada"},
        ]


def criar_cliente(
    integracao: dict[str, Any],
    settings: Settings,
    *,
    transport: httpx.AsyncBaseTransport | None = None,
) -> IfoodClient:
    if settings.mock:
        return MockIfoodClient(integracao, settings)
    return IfoodClient(integracao, settings, transport=transport)
