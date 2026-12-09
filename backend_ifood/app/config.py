"""Configuração do backend, lida do ambiente e do arquivo `.env`.

Mantemos tudo em um único objeto ``Settings`` para facilitar os testes: eles
podem criar uma instância e trocar qualquer campo sem tocar em variáveis de
ambiente do processo.
"""

from __future__ import annotations

import os
from dataclasses import dataclass, field
from pathlib import Path

try:
    from dotenv import load_dotenv
except ImportError:  # pragma: no cover - dotenv é opcional em runtime
    load_dotenv = None  # type: ignore[assignment]


RAIZ = Path(__file__).resolve().parent.parent

# Host oficial da Merchant API. O "sandbox" do iFood é lógico: usa a mesma API
# com uma loja e um aplicativo de teste fornecidos no cadastro do Portal do
# Desenvolvedor. Não há host separado de sandbox na documentação atual.
API_BASE_PRODUCAO = "https://merchant-api.ifood.com.br"


def _bool(valor: str | None, padrao: bool = False) -> bool:
    if valor is None or valor == "":
        return padrao
    return valor.strip().lower() in {"1", "true", "t", "yes", "y", "sim", "s"}


def _int(valor: str | None, padrao: int) -> int:
    try:
        return int(valor) if valor not in (None, "") else padrao
    except (TypeError, ValueError):
        return padrao


def _float(valor: str | None, padrao: float) -> float:
    try:
        return float(valor) if valor not in (None, "") else padrao
    except (TypeError, ValueError):
        return padrao


@dataclass
class Settings:
    """Configuração do serviço.

    Os nomes dos campos espelham as variáveis de ambiente (sem o prefixo
    ``IFOOD_``). Exemplo: ``IFOOD_MOCK=true`` -> ``Settings.mock == True``.
    """

    ambiente: str = "sandbox"
    api_base: str = API_BASE_PRODUCAO
    client_id: str = ""
    client_secret: str = ""
    merchant_id: str = ""
    empresa_id: str = "default"

    def __post_init__(self) -> None:
        # ``IFOOD_API_BASE`` só existe para casos em que o iFood indique outro
        # host. O padrão é sempre a Merchant API oficial.
        self.api_base = (self.api_base or API_BASE_PRODUCAO).strip().rstrip("/")

    # Comportamento
    poll_interval: int = 30
    auto_confirmar: bool = True
    mock: bool = False
    poller_ativo: bool = True

    # Segurança
    api_key: str = "dev-key"
    admin_key: str = "dev-admin-key"
    webhook_secret: str = ""
    cors_origins: list[str] = field(default_factory=lambda: ["*"])

    # Infra
    porta: int = 8107
    db_path: str = str(RAIZ / "data" / "ifood.db")
    http_timeout: float = 20.0

    @property
    def merchant_id_efetivo(self) -> str:
        return self.merchant_id.strip()

    @property
    def tem_credenciais(self) -> bool:
        return bool(self.client_id and self.client_secret and self.merchant_id)

    @property
    def sandbox(self) -> bool:
        return self.ambiente.strip().lower() != "production"

    @classmethod
    def carregar(cls, env_file: str | os.PathLike[str] | None = None) -> "Settings":
        if load_dotenv is not None:
            load_dotenv(dotenv_path=env_file or (RAIZ / ".env"), override=False)

        origens = os.getenv("IFOOD_CORS_ORIGINS", "*")
        return cls(
            ambiente=os.getenv("IFOOD_ENV", "sandbox"),
            api_base=os.getenv("IFOOD_API_BASE", "").strip(),
            client_id=os.getenv("IFOOD_CLIENT_ID", "").strip(),
            client_secret=os.getenv("IFOOD_CLIENT_SECRET", "").strip(),
            merchant_id=os.getenv("IFOOD_MERCHANT_ID", "").strip(),
            empresa_id=os.getenv("IFOOD_EMPRESA_ID", "default").strip() or "default",
            poll_interval=max(5, _int(os.getenv("IFOOD_POLL_INTERVAL"), 30)),
            auto_confirmar=_bool(os.getenv("IFOOD_AUTO_CONFIRM"), True),
            mock=_bool(os.getenv("IFOOD_MOCK"), False),
            poller_ativo=_bool(os.getenv("IFOOD_POLLER_ATIVO"), True),
            api_key=os.getenv("IFOOD_API_KEY", "dev-key"),
            admin_key=os.getenv("IFOOD_ADMIN_KEY", os.getenv("IFOOD_API_KEY", "dev-admin-key")),
            webhook_secret=os.getenv("IFOOD_WEBHOOK_SECRET", ""),
            cors_origins=[o.strip() for o in origens.split(",") if o.strip()] or ["*"],
            porta=_int(os.getenv("IFOOD_PORT"), 8107),
            db_path=os.getenv("IFOOD_DB_PATH", str(RAIZ / "data" / "ifood.db")),
            http_timeout=_float(os.getenv("IFOOD_HTTP_TIMEOUT"), 20.0),
        )
