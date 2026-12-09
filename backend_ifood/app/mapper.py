"""Normalização dos pedidos do iFood para o formato do Sistema Êxodo.

O app não deve conhecer os detalhes do payload do iFood. Este módulo traduz o
pedido bruto para um dicionário estável, com nomes em português, que o cliente
Flutter converte em ``Pedido``/``ItemPedido``/``DeliveryInfo``.
"""

from __future__ import annotations

from datetime import datetime, timezone
from typing import Any


# Situações internas usadas pelo backend/app.
PENDENTE = "pendente"
CONFIRMADO = "confirmado"
PRONTO = "pronto"
DESPACHADO = "despachado"
CONCLUIDO = "concluido"
CANCELADO = "cancelado"

_SITUACOES_VALIDAS = {
    PENDENTE,
    CONFIRMADO,
    PRONTO,
    DESPACHADO,
    CONCLUIDO,
    CANCELADO,
}

_MAPA_CODIGO = {
    "PLC": PENDENTE,
    "CFM": CONFIRMADO,
    "RTP": PRONTO,
    "DSP": DESPACHADO,
    "CON": CONCLUIDO,
    "CAN": CANCELADO,
}

_MAPA_FULL_CODE = [
    ("PLACED", PENDENTE),
    ("CONFIRMED", CONFIRMADO),
    ("READY", PRONTO),
    ("DISPATCH", DESPACHADO),
    ("CONCLUD", CONCLUIDO),
    ("CANCEL", CANCELADO),
    ("REJECT", CANCELADO),
]

_STATUS_LOCAL = {
    PENDENTE: "Pendente",
    CONFIRMADO: "Em Andamento",
    PRONTO: "Em Andamento",
    DESPACHADO: "Em Andamento",
    CONCLUIDO: "Concluído",
    CANCELADO: "Cancelado",
}


def situacao_de_evento(codigo: str | None, full_code: str | None = None) -> str | None:
    """Traduz o evento do iFood em uma situação interna.

    Aceita tanto o ``code`` curto (PLC/CFM/...) quanto o ``fullCode``
    (PLACED/CONFIRMED/...). Retorna ``None`` para eventos que não mudam o
    estado do pedido (ex.: avaliações, chat).
    """
    cod = (codigo or "").strip().upper()
    if cod in _MAPA_CODIGO:
        return _MAPA_CODIGO[cod]

    completo = (full_code or "").strip().upper()
    if not completo:
        return None
    for trecho, situacao in _MAPA_FULL_CODE:
        if trecho in completo:
            return situacao
    return None


def situacao_valida(situacao: str) -> bool:
    return situacao.lower() in _SITUACOES_VALIDAS


def status_local(situacao: str) -> str:
    return _STATUS_LOCAL.get(situacao.lower(), "Pendente")


def _dinheiro(valor: Any) -> float:
    try:
        return round(float(valor or 0), 2)
    except (TypeError, ValueError):
        return 0.0


def _texto(valor: Any) -> str | None:
    if valor is None:
        return None
    texto = str(valor).strip()
    return texto or None


def _primeiro(*valores: Any) -> Any:
    for valor in valores:
        if valor not in (None, "", {}):
            return valor
    return None


def _iso(valor: Any) -> str | None:
    texto = _texto(valor)
    if not texto:
        return None
    return texto


def _endereco(payload: dict[str, Any]) -> dict[str, Any] | None:
    entrega = payload.get("delivery") or {}
    endereco_bruto = entrega.get("deliveryAddress") or {}
    if not endereco_bruto:
        return None

    interno = endereco_bruto.get("address") or {}
    return {
        "formatado": _texto(endereco_bruto.get("formattedAddress")),
        "logradouro": _texto(_primeiro(interno.get("streetName"), interno.get("street"))),
        "numero": _texto(_primeiro(interno.get("streetNumber"), interno.get("number"))),
        "complemento": _texto(interno.get("complement")),
        "bairro": _texto(_primeiro(interno.get("neighborhood"), interno.get("district"))),
        "cidade": _texto(interno.get("city")),
        "uf": _texto(_primeiro(interno.get("state"), interno.get("uf"))),
        "cep": _texto(_primeiro(interno.get("postalCode"), interno.get("zipCode"))),
        "referencia": _texto(_primeiro(interno.get("reference"), interno.get("complement"))),
        "latitude": interno.get("latitude"),
        "longitude": interno.get("longitude"),
    }


def _cliente(payload: dict[str, Any]) -> dict[str, Any]:
    cliente = payload.get("customer") or {}
    telefone = cliente.get("phone") or {}
    if not isinstance(telefone, dict):
        telefone = {"number": telefone}
    return {
        "id": _texto(cliente.get("id")),
        "nome": _texto(cliente.get("name")) or "Cliente iFood",
        "telefone": _texto(_primeiro(telefone.get("number"), telefone.get("localizer"))),
        "documento": _texto(_primeiro(cliente.get("documentNumber"), cliente.get("document"))),
    }


def _adicionais(item: dict[str, Any]) -> list[dict[str, Any]]:
    adicionais = []
    for opcao in item.get("options") or []:
        if not isinstance(opcao, dict):
            continue
        adicionais.append(
            {
                "id": _texto(_primeiro(opcao.get("id"), opcao.get("uniqueId"))),
                "nome": _texto(opcao.get("name")) or "Adicional",
                "quantidade": _dinheiro(opcao.get("quantity") or 1),
                "preco": _dinheiro(opcao.get("unitPrice")),
            }
        )
    return adicionais


def _itens(payload: dict[str, Any]) -> list[dict[str, Any]]:
    itens = []
    for item in payload.get("items") or []:
        if not isinstance(item, dict):
            continue
        quantidade = _dinheiro(item.get("quantity") or 1)
        unitario = _dinheiro(item.get("unitPrice"))
        total = _dinheiro(item.get("totalPrice")) or round(unitario * quantidade, 2)
        itens.append(
            {
                "id": _texto(_primeiro(item.get("id"), item.get("uniqueId"))),
                "nome": _texto(item.get("name")) or "Item iFood",
                "quantidade": quantidade or 1,
                "preco_unitario": unitario,
                "preco_total": total,
                "observacoes": _texto(item.get("observations")),
                "adicionais": _adicionais(item),
            }
        )
    return itens


def _pagamentos(payload: dict[str, Any]) -> dict[str, Any]:
    pagamentos = payload.get("payments") or {}
    metodos = []
    for metodo in pagamentos.get("methods") or []:
        if not isinstance(metodo, dict):
            continue
        metodos.append(
            {
                "metodo": _texto(_primeiro(metodo.get("method"), metodo.get("type"))),
                "tipo": _texto(metodo.get("type")),
                "valor": _dinheiro(metodo.get("value")),
                "bandeira": _texto(_primeiro(metodo.get("brand"), metodo.get("cardBrand"))),
                "troco_para": _dinheiro(
                    (metodo.get("cash") or {}).get("changeFor")
                ),
                "prepago": bool(metodo.get("prepaid")),
            }
        )
    return {
        "prepago": _dinheiro(pagamentos.get("prepaid")),
        "pendente": _dinheiro(pagamentos.get("pending")),
        "metodos": metodos,
    }


def normalizar_pedido(
    payload: dict[str, Any],
    *,
    empresa_id: str,
    situacao: str = PENDENTE,
) -> dict[str, Any]:
    """Converte o pedido bruto do iFood no dicionário usado pelo app."""
    situacao = situacao if situacao_valida(situacao) else PENDENTE
    merchant = payload.get("merchant") or {}
    entrega = payload.get("delivery") or {}
    totais = payload.get("total") or {}

    return {
        "order_id": _texto(payload.get("id")) or "",
        "display_id": _texto(payload.get("displayId")),
        "empresa_id": empresa_id,
        "merchant_id": _texto(_primeiro(merchant.get("id"), payload.get("merchantId"))),
        "situacao": situacao,
        "status_sugerido": status_local(situacao),
        "criado_em": _iso(payload.get("createdAt")),
        "tipo": _texto(payload.get("orderType")),
        "canal": _texto(payload.get("salesChannel")),
        "cliente": _cliente(payload),
        "endereco": _endereco(payload),
        "entrega": {
            "modo": _texto(entrega.get("mode")) or _texto(payload.get("orderType")),
            "previsao": _iso(
                _primeiro(
                    entrega.get("deliveryDateTime"),
                    payload.get("preparationStartDateTime"),
                )
            ),
            "codigo_retirada": _texto(entrega.get("pickupCode")),
            "entregue_por": _texto(entrega.get("deliveredBy")),
        },
        "itens": _itens(payload),
        "pagamentos": _pagamentos(payload),
        "totais": {
            "subtotal": _dinheiro(totais.get("subTotal")),
            "taxa_entrega": _dinheiro(totais.get("deliveryFee")),
            "desconto": _dinheiro(totais.get("benefits")),
            "total": _dinheiro(_primeiro(totais.get("orderAmount"), totais.get("total"))),
        },
        "observacoes": _texto(_primeiro(payload.get("extraInfo"), payload.get("observations"))),
        "extra_info": _texto(payload.get("extraInfo")),
        "normalizado_em": datetime.now(timezone.utc).isoformat(),
    }
