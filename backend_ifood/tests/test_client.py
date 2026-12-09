from __future__ import annotations

import unittest

import httpx

from app.config import Settings
from app.ifood_client import (
    ACK_PATH,
    AUTH_PATH,
    CONFIRMAR_PATH,
    DESPACHAR_PATH,
    EVENTOS_PATH,
    IfoodClient,
    IfoodError,
    MERCHANTS_PATH,
    PEDIDO_PATH,
)


INTEGRACAO = {
    "empresa_id": "empresa-1",
    "merchant_id": "merchant-1",
    "client_id": "client-id",
    "client_secret": "client-secret",
    "ambiente": "sandbox",
    "auto_confirmar": True,
}

PEDIDO_DETALHE = {
    "id": "order-1",
    "displayId": "111",
    "merchant": {"id": "merchant-1"},
    "customer": {"name": "Cliente", "phone": {"number": "5511900000000"}},
    "items": [{"name": "Item", "quantity": 1, "unitPrice": 10, "totalPrice": 10}],
    "total": {"subTotal": 10, "deliveryFee": 0, "orderAmount": 10},
    "payments": {"prepaid": 10, "pending": 0, "methods": []},
    "orderType": "DELIVERY",
}


class FakeIfood:
    def __init__(self) -> None:
        self.chamadas: list[tuple[str, str, dict[str, str]]] = []

    def __call__(self, request: httpx.Request) -> httpx.Response:
        caminho = request.url.path
        self.chamadas.append(
            (
                request.method,
                caminho,
                {k.lower(): v for k, v in request.headers.items()},
            )
        )

        if caminho == AUTH_PATH:
            return httpx.Response(200, json={"accessToken": "tok-1", "expiresIn": 3600})
        if caminho == EVENTOS_PATH:
            return httpx.Response(
                200,
                json=[
                    {
                        "id": "evt-1",
                        "code": "PLC",
                        "fullCode": "PLACED",
                        "orderId": "order-1",
                        "merchantId": "merchant-1",
                    }
                ],
            )
        if caminho == ACK_PATH:
            return httpx.Response(202)
        if caminho == MERCHANTS_PATH:
            return httpx.Response(
                200,
                json=[{"id": "merchant-1", "name": "Loja Teste"}],
            )
        if caminho == PEDIDO_PATH.format(order_id="order-1"):
            return httpx.Response(200, json=PEDIDO_DETALHE)
        if caminho == CONFIRMAR_PATH.format(order_id="order-1"):
            return httpx.Response(202)
        if caminho == DESPACHAR_PATH.format(order_id="order-1"):
            return httpx.Response(202)
        return httpx.Response(404, json={"message": "não encontrado"})


class IfoodClientTests(unittest.IsolatedAsyncioTestCase):
    def _settings(self) -> Settings:
        return Settings(
            api_base="https://ifood.test",
            http_timeout=5,
            mock=False,
            db_path=":memory:",
        )

    async def test_fluxo_de_polling_e_acoes(self) -> None:
        fake = FakeIfood()
        cliente = IfoodClient(
            INTEGRACAO, self._settings(), transport=httpx.MockTransport(fake)
        )

        eventos = await cliente.poll_events()
        self.assertEqual(len(eventos), 1)
        self.assertEqual(eventos[0]["orderId"], "order-1")

        # O token foi usado no polling e o merchant foi filtrado.
        _, _, headers = fake.chamadas[-1]
        self.assertEqual(headers["authorization"], "Bearer tok-1")
        self.assertEqual(headers["x-polling-merchants"], "merchant-1")

        await cliente.ack_events(eventos)
        self.assertEqual(fake.chamadas[-1][1], ACK_PATH)

        pedido = await cliente.obter_pedido("order-1")
        self.assertEqual(pedido["id"], "order-1")

        merchants = await cliente.listar_merchants()
        self.assertEqual(merchants[0]["id"], "merchant-1")

        await cliente.confirmar("order-1")
        self.assertEqual(fake.chamadas[-1][1], CONFIRMAR_PATH.format(order_id="order-1"))

        await cliente.despachar("order-1")
        self.assertEqual(fake.chamadas[-1][1], DESPACHAR_PATH.format(order_id="order-1"))

        await cliente.aclose()

    async def test_token_reaproveitado_entre_chamadas(self) -> None:
        fake = FakeIfood()
        cliente = IfoodClient(
            INTEGRACAO, self._settings(), transport=httpx.MockTransport(fake)
        )
        await cliente.poll_events()
        await cliente.obter_pedido("order-1")

        logins = [c for c in fake.chamadas if c[1] == AUTH_PATH]
        self.assertEqual(len(logins), 1, "o token deveria ser reaproveitado")
        await cliente.aclose()

    async def test_fallback_snake_case_no_oauth(self) -> None:
        chamadas: list[bytes] = []

        def handler(request: httpx.Request) -> httpx.Response:
            if request.url.path == AUTH_PATH:
                chamadas.append(request.content)
                if len(chamadas) == 1:
                    return httpx.Response(400, json={"error": "invalid_request"})
                return httpx.Response(200, json={"access_token": "tok-2", "expires_in": 3600})
            return httpx.Response(200, json=[])

        cliente = IfoodClient(
            INTEGRACAO, self._settings(), transport=httpx.MockTransport(handler)
        )
        eventos = await cliente.poll_events()
        self.assertEqual(eventos, [])
        self.assertEqual(len(chamadas), 2)
        self.assertIn(b"clientId", chamadas[0])
        self.assertIn(b"client_id", chamadas[1])
        await cliente.aclose()

    async def test_renova_token_no_401(self) -> None:
        estado = {"pedido": 0, "logins": 0}

        def handler(request: httpx.Request) -> httpx.Response:
            caminho = request.url.path
            if caminho == AUTH_PATH:
                estado["logins"] += 1
                return httpx.Response(
                    200, json={"accessToken": f"tok-{estado['logins']}", "expiresIn": 3600}
                )
            if caminho == PEDIDO_PATH.format(order_id="order-1"):
                estado["pedido"] += 1
                if estado["pedido"] == 1:
                    return httpx.Response(401, json={"error": "expired"})
                return httpx.Response(200, json=PEDIDO_DETALHE)
            return httpx.Response(200, json=[])

        cliente = IfoodClient(
            INTEGRACAO, self._settings(), transport=httpx.MockTransport(handler)
        )
        pedido = await cliente.obter_pedido("order-1")
        self.assertEqual(pedido["id"], "order-1")
        self.assertEqual(estado["logins"], 2)
        await cliente.aclose()

    async def test_erro_vira_ifood_error(self) -> None:
        def handler(request: httpx.Request) -> httpx.Response:
            if request.url.path == AUTH_PATH:
                return httpx.Response(401, json={"error": "invalid_client"})
            return httpx.Response(500)

        cliente = IfoodClient(
            INTEGRACAO, self._settings(), transport=httpx.MockTransport(handler)
        )
        with self.assertRaises(IfoodError) as ctx:
            await cliente.poll_events()
        self.assertEqual(ctx.exception.status_code, 401)
        await cliente.aclose()


if __name__ == "__main__":
    unittest.main()
