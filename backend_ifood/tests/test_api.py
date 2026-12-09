from __future__ import annotations

import hashlib
import hmac
import json
import tempfile
import unittest
from pathlib import Path

from fastapi.testclient import TestClient

from app.config import Settings
from app.main import create_app


class ApiTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.settings = Settings(
            mock=True,
            api_key="chave-app",
            admin_key="chave-admin",
            empresa_id="empresa-teste",
            db_path=str(Path(self._tmp.name) / "ifood.db"),
            poller_ativo=False,
        )
        self.app = create_app(self.settings)
        self._ctx = TestClient(self.app)
        self.client = self._ctx.__enter__()

    def tearDown(self) -> None:
        self._ctx.__exit__(None, None, None)
        self._tmp.cleanup()

    @property
    def headers(self) -> dict[str, str]:
        return {"x-api-key": "chave-app"}

    @property
    def admin_headers(self) -> dict[str, str]:
        return {"x-admin-key": "chave-admin"}

    def _sync(self) -> dict:
        resposta = self.client.post(
            "/api/ifood/sincronizar", headers=self.headers, json={}
        )
        self.assertEqual(resposta.status_code, 200, resposta.text)
        return resposta.json()

    def test_health_e_status(self) -> None:
        resposta = self.client.get("/health")
        self.assertEqual(resposta.status_code, 200)
        dados = resposta.json()
        self.assertTrue(dados["ok"])
        self.assertTrue(dados["mock"])
        self.assertEqual(dados["integracoes_ativas"], 1)

        resposta = self.client.get("/api/ifood/status", headers=self.headers)
        self.assertEqual(resposta.status_code, 200)
        self.assertEqual(len(resposta.json()["integracoes"]), 1)

    def test_exige_api_key(self) -> None:
        self.assertEqual(self.client.get("/api/ifood/pedidos").status_code, 401)
        self.assertEqual(
            self.client.get(
                "/api/ifood/pedidos", headers={"x-api-key": "errada"}
            ).status_code,
            401,
        )

    def test_recebe_importa_e_muda_status(self) -> None:
        resultado = self._sync()
        self.assertEqual(resultado["resultado"][0]["pedidos_novos"], 1)

        lista = self.client.get("/api/ifood/pedidos", headers=self.headers).json()
        self.assertEqual(lista["total"], 1)
        order_id = lista["pedidos"][0]["order_id"]
        # Auto-confirmação ligada: já nasce confirmado.
        self.assertEqual(lista["pedidos"][0]["situacao"], "confirmado")

        detalhe = self.client.get(
            f"/api/ifood/pedidos/{order_id}", headers=self.headers
        ).json()
        self.assertEqual(detalhe["pedido"]["situacao"], "confirmado")
        self.assertEqual(detalhe["pedido"]["pedido"]["cliente"]["nome"],
                         "Cliente de Demonstração")

        resposta = self.client.post(
            f"/api/ifood/pedidos/{order_id}/despachar", headers=self.headers
        )
        self.assertEqual(resposta.status_code, 200, resposta.text)
        self.assertEqual(resposta.json()["pedido"]["situacao"], "despachado")

        resposta = self.client.post(
            f"/api/ifood/pedidos/{order_id}/cancelar",
            headers=self.headers,
            json={"motivo": "Cliente desistiu", "cancel_code_id": "501"},
        )
        self.assertEqual(resposta.status_code, 200, resposta.text)
        self.assertEqual(resposta.json()["pedido"]["situacao"], "cancelado")

        motivos = self.client.get(
            f"/api/ifood/pedidos/{order_id}/motivos-cancelamento", headers=self.headers
        )
        self.assertEqual(motivos.status_code, 200)
        self.assertGreaterEqual(len(motivos.json()["motivos"]), 1)

        self.assertTrue(
            self.client.post(
                f"/api/ifood/pedidos/{order_id}/importado",
                headers=self.headers,
                json={"importado": True},
            ).json()["importado"]
        )

    def test_pedido_inexistente(self) -> None:
        resposta = self.client.get("/api/ifood/pedidos/nao-existe", headers=self.headers)
        self.assertEqual(resposta.status_code, 404)

    def test_webhook_recebe_evento(self) -> None:
        evento = {
            "id": "wh-1",
            "code": "PLC",
            "fullCode": "PLACED",
            "orderId": "pedido-webhook",
            "merchantId": "mock-merchant",
        }
        resposta = self.client.post("/webhook/ifood", json=evento)
        self.assertEqual(resposta.status_code, 200, resposta.text)
        self.assertEqual(resposta.json()["recebidos"], 1)

        # Reenvio do mesmo evento não duplica o pedido.
        self.client.post("/webhook/ifood", json=evento)
        lista = self.client.get("/api/ifood/pedidos", headers=self.headers).json()
        ids = [p["order_id"] for p in lista["pedidos"]]
        self.assertEqual(ids.count("pedido-webhook"), 1)

    def test_administracao_de_integracoes(self) -> None:
        self.assertEqual(
            self.client.get("/api/ifood/integracoes").status_code, 401
        )

        resposta = self.client.get(
            "/api/ifood/integracoes", headers=self.admin_headers
        )
        self.assertEqual(resposta.status_code, 200)
        self.assertEqual(len(resposta.json()["integracoes"]), 1)

        nova = {
            "empresa_id": "empresa-2",
            "merchant_id": "merchant-2",
            "client_id": "id-2",
            "client_secret": "secret-2",
            "ambiente": "production",
            "auto_confirmar": False,
        }
        resposta = self.client.post(
            "/api/ifood/integracoes", headers=self.admin_headers, json=nova
        )
        self.assertEqual(resposta.status_code, 200, resposta.text)

        teste = self.client.post(
            "/api/ifood/integracoes/testar",
            headers=self.admin_headers,
            json={"empresa_id": "empresa-2"},
        )
        self.assertEqual(teste.status_code, 200)
        self.assertTrue(teste.json()["resultados"][0]["ok"])

        merchants = self.client.get(
            "/api/ifood/integracoes/merchants", headers=self.admin_headers
        )
        self.assertEqual(merchants.status_code, 200, merchants.text)
        resultados = merchants.json()["resultados"]
        self.assertTrue(all(r["ok"] for r in resultados))
        self.assertTrue(
            any(
                r["merchants"][0]["id"] == "merchant-2"
                for r in resultados
                if r["empresa_id"] == "empresa-2"
            )
        )

        remocao = self.client.delete(
            "/api/ifood/integracoes/empresa-2", headers=self.admin_headers
        )
        self.assertEqual(remocao.status_code, 200)
        self.assertFalse(remocao.json().get("erro"))


class WebhookAssinaturaTests(unittest.TestCase):
    def test_assinatura_hmac(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            settings = Settings(
                mock=True,
                api_key="k",
                admin_key="a",
                webhook_secret="segredo",
                empresa_id="empresa-teste",
                db_path=str(Path(tmp) / "ifood.db"),
                poller_ativo=False,
            )
            app = create_app(settings)
            with TestClient(app) as cliente:
                evento = {
                    "id": "evt-assinado",
                    "code": "PLC",
                    "orderId": "pedido-assinado",
                    "merchantId": "mock-merchant",
                }
                corpo = json.dumps(evento).encode()

                sem = cliente.post("/webhook/ifood", content=corpo)
                self.assertEqual(sem.status_code, 401)

                assinatura = hmac.new(
                    b"segredo", corpo, hashlib.sha256
                ).hexdigest()
                com = cliente.post(
                    "/webhook/ifood",
                    content=corpo,
                    headers={"x-ifood-signature": assinatura},
                )
                self.assertEqual(com.status_code, 200, com.text)


if __name__ == "__main__":
    unittest.main()
