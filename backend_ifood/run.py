"""Ponto de entrada do backend.

Uso local:
    python run.py

Em produção (Docker/Railway/Render), o comando equivalente é:
    uvicorn app.main:create_app --factory --host 0.0.0.0 --port 8099
"""

from __future__ import annotations

import logging

import uvicorn

from app.config import Settings


def main() -> None:
    settings = Settings.carregar()
    logging.basicConfig(
        level=logging.INFO,
        format="%(asctime)s %(levelname)-8s %(name)s: %(message)s",
    )
    if settings.mock:
        logging.getLogger("ifood").warning(
            "MODO MOCK ativo: nenhuma chamada real ao iFood será feita."
        )
    uvicorn.run(
        "app.main:create_app",
        factory=True,
        host="0.0.0.0",
        port=settings.porta,
        log_level="info",
    )


if __name__ == "__main__":
    main()
