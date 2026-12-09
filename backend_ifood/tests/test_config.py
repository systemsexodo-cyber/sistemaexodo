from __future__ import annotations

import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from app.config import API_BASE_PRODUCAO, Settings


class SettingsTests(unittest.TestCase):
    def test_host_oficial_e_o_padrao(self) -> None:
        settings = Settings()
        self.assertTrue(settings.sandbox)
        self.assertEqual(settings.api_base, API_BASE_PRODUCAO)

    def test_ambiente_nao_troca_o_host(self) -> None:
        # O "sandbox" do iFood é lógico (loja/app de teste), não outro host.
        sandbox = Settings(ambiente="sandbox")
        producao = Settings(ambiente="production")
        self.assertEqual(sandbox.api_base, API_BASE_PRODUCAO)
        self.assertEqual(producao.api_base, API_BASE_PRODUCAO)

    def test_api_base_explicito_tem_prioridade(self) -> None:
        settings = Settings(api_base="https://ifood.test/")
        self.assertEqual(settings.api_base, "https://ifood.test")

    def test_carregar_mantem_host_oficial(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            env_inexistente = Path(tmp) / ".env"
            for ambiente in ("sandbox", "production"):
                with mock.patch.dict(
                    os.environ,
                    {"IFOOD_ENV": ambiente, "IFOOD_API_BASE": ""},
                    clear=False,
                ):
                    settings = Settings.carregar(env_file=env_inexistente)
                self.assertEqual(settings.api_base, API_BASE_PRODUCAO)

            with mock.patch.dict(
                os.environ,
                {
                    "IFOOD_ENV": "sandbox",
                    "IFOOD_API_BASE": "https://outro.host/",
                },
                clear=False,
            ):
                settings = Settings.carregar(env_file=env_inexistente)
            self.assertEqual(settings.api_base, "https://outro.host")


if __name__ == "__main__":
    unittest.main()
