from __future__ import annotations

import unittest

from app import mapper


PEDIDO = {
    "id": "abc-123",
    "displayId": "4321",
    "merchant": {"id": "merchant-1", "name": "Loja"},
    "customer": {
        "id": "cli-1",
        "name": "Maria Silva",
        "phone": {"number": "5511988887777", "localizer": "8888"},
        "documentNumber": "12345678909",
    },
    "items": [
        {
            "id": "item-1",
            "name": "Pizza Grande",
            "quantity": 1,
            "unitPrice": 49.9,
            "totalPrice": 49.9,
            "observations": "Sem cebola",
            "options": [
                {"name": "Borda catupiry", "quantity": 1, "unitPrice": 8.0}
            ],
        },
        {
            "id": "item-2",
            "name": "Refrigerante",
            "quantity": 2,
            "unitPrice": 6.0,
            "totalPrice": 12.0,
        },
    ],
    "total": {
        "subTotal": 61.9,
        "deliveryFee": 7.0,
        "benefits": 5.0,
        "orderAmount": 63.9,
    },
    "payments": {
        "prepaid": 63.9,
        "pending": 0.0,
        "methods": [
            {"method": "CREDIT", "type": "ONLINE", "value": 63.9, "brand": "VISA"}
        ],
    },
    "delivery": {
        "mode": "DELIVERY",
        "deliveryDateTime": "2026-12-07T20:30:00Z",
        "deliveryAddress": {
            "formattedAddress": "Rua A, 10 - Centro, São Paulo/SP",
            "address": {
                "streetName": "Rua A",
                "streetNumber": "10",
                "complement": "Apto 2",
                "neighborhood": "Centro",
                "city": "São Paulo",
                "state": "SP",
                "postalCode": "01001000",
                "latitude": -23.5,
                "longitude": -46.6,
            },
        },
    },
    "orderType": "DELIVERY",
    "salesChannel": "IFOOD",
    "createdAt": "2026-12-07T20:00:00Z",
    "extraInfo": "Entregar na portaria",
}


class MapperTests(unittest.TestCase):
    def test_eventos_por_codigo(self) -> None:
        self.assertEqual(mapper.situacao_de_evento("PLC"), "pendente")
        self.assertEqual(mapper.situacao_de_evento("CFM"), "confirmado")
        self.assertEqual(mapper.situacao_de_evento("RTP"), "pronto")
        self.assertEqual(mapper.situacao_de_evento("DSP"), "despachado")
        self.assertEqual(mapper.situacao_de_evento("CON"), "concluido")
        self.assertEqual(mapper.situacao_de_evento("CAN"), "cancelado")

    def test_eventos_por_full_code(self) -> None:
        self.assertEqual(mapper.situacao_de_evento(None, "PLACED"), "pendente")
        self.assertEqual(mapper.situacao_de_evento(None, "CONFIRMED"), "confirmado")
        self.assertEqual(mapper.situacao_de_evento(None, "READY_TO_PICKUP"), "pronto")
        self.assertEqual(mapper.situacao_de_evento(None, "DISPATCHED"), "despachado")
        self.assertEqual(mapper.situacao_de_evento(None, "CONCLUDED"), "concluido")
        self.assertEqual(mapper.situacao_de_evento(None, "CANCELLED"), "cancelado")

    def test_evento_desconhecido(self) -> None:
        self.assertIsNone(mapper.situacao_de_evento("XYZ", "SOMETHING_ELSE"))

    def test_normalizacao_completa(self) -> None:
        pedido = mapper.normalizar_pedido(
            PEDIDO, empresa_id="empresa-1", situacao="confirmado"
        )

        self.assertEqual(pedido["order_id"], "abc-123")
        self.assertEqual(pedido["display_id"], "4321")
        self.assertEqual(pedido["empresa_id"], "empresa-1")
        self.assertEqual(pedido["situacao"], "confirmado")
        self.assertEqual(pedido["status_sugerido"], "Em Andamento")

        self.assertEqual(pedido["cliente"]["nome"], "Maria Silva")
        self.assertEqual(pedido["cliente"]["telefone"], "5511988887777")
        self.assertEqual(pedido["cliente"]["documento"], "12345678909")

        self.assertEqual(pedido["endereco"]["logradouro"], "Rua A")
        self.assertEqual(pedido["endereco"]["numero"], "10")
        self.assertEqual(pedido["endereco"]["bairro"], "Centro")
        self.assertEqual(pedido["endereco"]["cep"], "01001000")
        self.assertEqual(pedido["endereco"]["latitude"], -23.5)

        self.assertEqual(len(pedido["itens"]), 2)
        self.assertEqual(pedido["itens"][0]["nome"], "Pizza Grande")
        self.assertEqual(pedido["itens"][0]["adicionais"][0]["nome"], "Borda catupiry")
        self.assertEqual(pedido["itens"][1]["quantidade"], 2)

        self.assertEqual(pedido["totais"]["subtotal"], 61.9)
        self.assertEqual(pedido["totais"]["taxa_entrega"], 7.0)
        self.assertEqual(pedido["totais"]["desconto"], 5.0)
        self.assertEqual(pedido["totais"]["total"], 63.9)

        self.assertEqual(pedido["pagamentos"]["prepago"], 63.9)
        self.assertEqual(pedido["pagamentos"]["metodos"][0]["metodo"], "CREDIT")
        self.assertEqual(pedido["pagamentos"]["metodos"][0]["bandeira"], "VISA")

        self.assertEqual(pedido["observacoes"], "Entregar na portaria")
        self.assertEqual(pedido["entrega"]["codigo_retirada"], None)

    def test_payload_minimo_nao_quebra(self) -> None:
        pedido = mapper.normalizar_pedido({"id": "x"}, empresa_id="e")
        self.assertEqual(pedido["order_id"], "x")
        self.assertEqual(pedido["itens"], [])
        self.assertIsNone(pedido["endereco"])
        self.assertEqual(pedido["totais"]["total"], 0.0)
        self.assertEqual(pedido["cliente"]["nome"], "Cliente iFood")

    def test_situacao_invalida_cai_para_pendente(self) -> None:
        pedido = mapper.normalizar_pedido(PEDIDO, empresa_id="e", situacao="xx")
        self.assertEqual(pedido["situacao"], "pendente")


if __name__ == "__main__":
    unittest.main()
