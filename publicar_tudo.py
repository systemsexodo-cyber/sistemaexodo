#!/usr/bin/env python3
"""
Publica uma versão nova em UM comando, nos dois canais:

  1. bump da versão (código + pubspec);
  2. `flutter build windows --release`  -> pacote .zip do programa;
  3. `flutter build web --release`      -> build servido pelo site da central;
  4. upload do .zip (+ detalhes) para o bucket `atualizacoes`;
  5. grava a versão na `bridge_config` (global ou por empresa);
  6. histórico em HISTORICO_VERSOES.md.

Uso:
  python publicar_tudo.py                          # global, versão do código
  python publicar_tudo.py global 1.0.61
  python publicar_tudo.py <ID_DA_EMPRESA> 1.0.61 --force
  python publicar_tudo.py global 1.0.61 --notas "corrige o caixa"
  python publicar_tudo.py --sem-build-windows      # reaproveita o build atual
  python publicar_tudo.py --sem-build-web          # não mexe no site
  python publicar_tudo.py --simular                # mostra tudo, não envia nada

`--force` publica a versão com prefixo `!`: o app aplica em todo cliente cuja
versão instalada for DIFERENTE (é assim que se faz downgrade).
"""

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from urllib.parse import urlparse

# O console do Windows abre em cp1252 e explode com acento/emoji.
try:
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")
except Exception:
    pass

BASE_DIR = os.path.dirname(os.path.abspath(__file__))
BUCKET = "atualizacoes"
PASTA_WEB = os.path.join(BASE_DIR, "build", "web")
PASTA_WINDOWS = os.path.join(BASE_DIR, "build", "windows", "x64", "runner", "Release")

# Pastas dentro de build/web que NÃO vêm do Flutter e o build apaga.
# `central-servidor` é o painel copiado para o site.
EXTRAS_DO_SITE = ["central-servidor"]

ARQUIVO_VERSAO_CODIGO = os.path.join(
    BASE_DIR, "lib", "services", "app_update_service.dart"
)
ARQUIVO_PUBSPEC = os.path.join(BASE_DIR, "pubspec.yaml")
ARQUIVO_INSTALADOR = os.path.join(BASE_DIR, "Instalador_Exodo_Completo.iss")
PASTA_MIGRACOES = os.path.join(BASE_DIR, "scripts", "migrations")


def log(msg=""):
    print(msg, flush=True)


def titulo(texto):
    log("=" * 64)
    log(f"   {texto}")
    log("=" * 64)


def ler_env():
    env = {}
    caminho = os.path.join(BASE_DIR, ".env")
    if os.path.exists(caminho):
        with open(caminho, "r", encoding="utf-8", errors="ignore") as f:
            for linha in f:
                linha = linha.strip()
                if linha and not linha.startswith("#") and "=" in linha:
                    chave, valor = linha.split("=", 1)
                    env[chave.strip()] = valor.strip().strip('"').strip("'")
    return env


def versao_valida(versao):
    return bool(re.fullmatch(r"\d+(\.\d+)*", str(versao or "").strip()))


def ler_versao_do_codigo():
    from publicar_pacote_comum import ler_versao_do_codigo as ler

    return ler(BASE_DIR)


def gravar_versao_no_codigo(versao):
    """Ajusta a versão nos TRÊS pontos que precisam concordar.

    `currentAppVersion` (o que o app reporta), `version:` do pubspec (site) e
    `MyAppVersion` do instalador. Sem o terceiro, o `Setup_*.exe` saía com o
    número antigo e o cliente instalado por ele ficava com uma versão que não
    batia com o pacote publicado — mais um caminho para o laço.
    """
    mudou = []

    with open(ARQUIVO_VERSAO_CODIGO, "r", encoding="utf-8") as f:
        codigo = f.read()
    novo = re.sub(
        r'(currentAppVersion\s*=\s*")[^"]+(")',
        lambda m: m.group(1) + versao + m.group(2),
        codigo,
        count=1,
    )
    if novo != codigo:
        with open(ARQUIVO_VERSAO_CODIGO, "w", encoding="utf-8") as f:
            f.write(novo)
        mudou.append("lib/services/app_update_service.dart")

    with open(ARQUIVO_PUBSPEC, "r", encoding="utf-8") as f:
        pubspec = f.read()
    # build_number acompanha o último segmento (1.0.61+61)
    numero = int(str(versao).split(".")[-1]) if str(versao).split(".")[-1].isdigit() else 0
    novo_pub = re.sub(
        r"(?m)^version:\s*\S+",
        f"version: {versao}+{numero}",
        pubspec,
        count=1,
    )
    if novo_pub != pubspec:
        with open(ARQUIVO_PUBSPEC, "w", encoding="utf-8") as f:
            f.write(novo_pub)
        mudou.append("pubspec.yaml")

    if os.path.exists(ARQUIVO_INSTALADOR):
        with open(ARQUIVO_INSTALADOR, "r", encoding="utf-8", errors="ignore") as f:
            instalador = f.read()
        novo_iss = re.sub(
            r'(#define\s+MyAppVersion\s+")([^"]+)(")',
            lambda m: m.group(1) + versao + m.group(3),
            instalador,
            count=1,
        )
        if novo_iss != instalador:
            with open(ARQUIVO_INSTALADOR, "w", encoding="utf-8") as f:
                f.write(novo_iss)
            mudou.append("Instalador_Exodo_Completo.iss")

    return mudou


def versao_publicada_atual(supabase_url, chave, config_id):
    """Versão publicada hoje neste canal ('' quando não há registro)."""
    import requests

    try:
        resposta = requests.get(
            f"{supabase_url}/rest/v1/bridge_config",
            params={"id": f"eq.{config_id}", "select": "version"},
            headers={"apikey": chave, "Authorization": f"Bearer {chave}"},
            timeout=20,
        )
        if resposta.status_code != 200:
            return ""
        linhas = resposta.json() or []
        return str((linhas[0] or {}).get("version") or "").strip()
    except Exception:
        return ""


def comparar_versoes(a, b):
    """a<b -> -1, a==b -> 0, a>b -> 1 (ignora o '!')."""
    def pedacos(v):
        return [int(p) if p.isdigit() else 0
                for p in str(v or "").replace("!", "").strip().split(".")]

    pa, pb = pedacos(a), pedacos(b)
    for i in range(max(len(pa), len(pb))):
        va = pa[i] if i < len(pa) else 0
        vb = pb[i] if i < len(pb) else 0
        if va != vb:
            return -1 if va < vb else 1
    return 0


def achar_flutter():
    """Descobre o flutter mesmo quando ele não está no PATH do processo.

    O painel da central roda este script sem herdar o PATH do PowerShell, então
    `flutter` dava "comando não encontrado". Procuramos na ordem: PATH, variável
    FLUTTER_ROOT, o SDK que o projeto já usa (.dart_tool/package_config.json) e
    os diretórios mais comuns.
    """
    achado = shutil.which("flutter")
    if achado:
        return achado

    candidatos = []
    raiz = os.environ.get("FLUTTER_ROOT", "").strip()
    if raiz:
        candidatos.append(os.path.join(raiz, "bin", "flutter.bat"))

    try:
        with open(
            os.path.join(BASE_DIR, ".dart_tool", "package_config.json"),
            encoding="utf-8",
        ) as arquivo:
            for pacote in json.load(arquivo).get("packages") or []:
                if pacote.get("name") != "flutter":
                    continue
                uri = str(pacote.get("rootUri", ""))
                if uri.startswith("file:///"):
                    # <sdk>/packages/flutter  ->  <sdk>/bin/flutter.bat
                    caminho = uri[len("file:///") :]
                    sdk = os.path.dirname(os.path.dirname(caminho))
                    candidatos.append(os.path.join(sdk, "bin", "flutter.bat"))
                break
    except Exception:
        pass

    candidatos += [
        "C:/src/flutter/bin/flutter.bat",
        "C:/flutter/bin/flutter.bat",
        "C:/dev/flutter/bin/flutter.bat",
        os.path.expanduser("~/flutter/bin/flutter.bat"),
    ]
    for candidato in candidatos:
        if candidato and os.path.isfile(candidato):
            return candidato
    return None


def rodar(comando, descricao):
    """Roda um comando no projeto; devolve (ok, mensagem)."""
    comando = list(comando)
    if comando and comando[0] == "flutter":
        caminho = achar_flutter()
        if caminho:
            comando[0] = caminho
    if os.name == "nt" and comando and comando[0].lower().endswith(
        (".bat", ".cmd")
    ):
        comando = ["cmd", "/c"] + comando
    log(f"▶ {descricao}")
    log(f"  $ {' '.join(comando)}")
    try:
        processo = subprocess.Popen(
            comando,
            cwd=BASE_DIR,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            bufsize=0,
        )
    except FileNotFoundError:
        return False, (
            f"comando não encontrado: {comando[0]}"
            + (
                " — instale o Flutter ou defina FLUTTER_ROOT"
                if comando[0].lower().endswith("flutter") or comando[0] == "flutter"
                else ""
            )
        )
    saida_bytes = bytearray()
    try:
        while True:
            pedaco = processo.stdout.read(4096)
            if not pedaco:
                break
            saida_bytes.extend(pedaco)
            try:
                texto = pedaco.decode("utf-8", errors="replace")
            except Exception:
                texto = pedaco.decode("cp1252", errors="replace")
            sys.stdout.write(texto)
            sys.stdout.flush()
    finally:
        try:
            processo.stdout.close()
        except Exception:
            pass
    processo.wait()
    saida = saida_bytes.decode("utf-8", errors="replace")
    if processo.returncode != 0:
        ultimas = "\n".join(saida.strip().splitlines()[-15:])
        return False, f"{descricao} falhou (código {processo.returncode}):\n{ultimas}"
    if "Out of memory" in saida or "OutOfMemory" in saida:
        return False, "compilação sem memória: feche programas e tente de novo"
    log("  ✓ ok")
    return True, ""


def guardar_extras_do_site():
    """Copia as pastas que o `flutter build web` apaga (ex: central-servidor)."""
    temporario = tempfile.mkdtemp(prefix="site_extras_")
    guardadas = []
    for nome in EXTRAS_DO_SITE:
        origem = os.path.join(PASTA_WEB, nome)
        if os.path.isdir(origem):
            shutil.copytree(origem, os.path.join(temporario, nome))
            guardadas.append(nome)
    return temporario, guardadas


def devolver_extras_do_site(temporario, guardadas):
    for nome in guardadas:
        origem = os.path.join(temporario, nome)
        destino = os.path.join(PASTA_WEB, nome)
        if os.path.isdir(origem):
            if os.path.isdir(destino):
                shutil.rmtree(destino, ignore_errors=True)
            shutil.copytree(origem, destino)
    shutil.rmtree(temporario, ignore_errors=True)
    return guardadas


# Host pelo qual o CLIENTE alcança a nuvem. Precisa ser o nome que o Tailscale
# Funnel publica (conferido com `tailscale status`: exodosystems).
# Um host que não resolve grava uma URL morta na `bridge_config` e o cliente
# falha o download sem conseguir atualizar.
HOST_PUBLICO_PADRAO = "https://exodosystems.tail9b4943.ts.net"


def url_publica_base(env, supabase_url):
    """Endereço que o CLIENTE alcança para baixar o pacote.

    O `.env` aponta para o Kong local (`http://localhost:8001`); gravar essa URL
    na `bridge_config` faz o cliente do outro computador tentar baixar de si
    mesmo e falhar com "conexão recusada" (erro 1225).
    """
    for nome in (
        "SUPABASE_PUBLIC_URL",
        "SUPABASE_FUNNEL_URL",
        "SUPABASE_URL_PUBLICA",
    ):
        valor = (env.get(nome) or "").strip().rstrip("/")
        if valor.startswith("http"):
            return valor
    host = (urlparse(supabase_url).hostname or "").lower()
    if host in ("localhost", "127.0.0.1", "::1", "0.0.0.0"):
        return HOST_PUBLICO_PADRAO
    return supabase_url


def enviar_pacote(supabase_url, chave, caminho_zip, nome_arquivo, base_publica=None):
    """Sobe o .zip no bucket. Devolve a URL pública."""
    import requests

    cabecalhos = {
        "Authorization": f"Bearer {chave}",
        "apikey": chave,
        "x-upsert": "true",
        "Content-Type": "application/octet-stream",
    }
    url_upload = f"{supabase_url}/storage/v1/object/{BUCKET}/{nome_arquivo}"
    with open(caminho_zip, "rb") as f:
        dados = f.read()
    resposta = requests.post(url_upload, data=dados, headers=cabecalhos, timeout=600)
    if resposta.status_code not in (200, 201):
        raise RuntimeError(
            f"upload falhou: HTTP {resposta.status_code} - {resposta.text[:200]}"
        )
    return f"{base_publica or supabase_url}/storage/v1/object/public/{BUCKET}/{nome_arquivo}"


def gravar_publicacao(supabase_url, chave, config_id, versao, url):
    """Cria ou atualiza a linha da `bridge_config` (upsert de verdade)."""
    import requests

    cabecalhos = {
        "apikey": chave,
        "Authorization": f"Bearer {chave}",
        "Content-Type": "application/json",
        "Prefer": "resolution=merge-duplicates,return=representation",
    }
    resposta = requests.post(
        f"{supabase_url}/rest/v1/bridge_config?on_conflict=id",
        json={"id": config_id, "version": versao, "download_url": url, "ativo": True},
        headers=cabecalhos,
        timeout=30,
    )
    if resposta.status_code not in (200, 201):
        raise RuntimeError(
            f"bridge_config falhou: HTTP {resposta.status_code} - {resposta.text[:200]}"
        )
    linhas = resposta.json()
    if not linhas or linhas[0].get("version") != versao:
        raise RuntimeError("a bridge_config não confirmou a versão gravada")
    return linhas[0]


def main():
    parser = argparse.ArgumentParser(description="Publica uma versão nos dois canais")
    parser.add_argument("destino", nargs="?", default="global",
                        help="'global' (todos) ou o ID da empresa")
    parser.add_argument("versao", nargs="?", default="",
                        help="versão a publicar (padrão: a do código)")
    parser.add_argument("--force", action="store_true",
                        help="publica com '!' (aplica também em downgrade)")
    parser.add_argument("--notas", default="", help="o que mudou nesta versão")
    parser.add_argument("--sem-build-windows", action="store_true",
                        help="reaproveita o build Release atual")
    parser.add_argument("--sem-build-web", action="store_true",
                        help="não recompila o site")
    parser.add_argument("--simular", action="store_true",
                        help="faz tudo, menos enviar/gravar na nuvem")
    args = parser.parse_args()

    from publicar_pacote_comum import (
        binario_confere_versao,
        empacotar_programa,
        enviar_notas,
        nome_pacote,
        registrar_historico,
    )

    env = ler_env()
    supabase_url = (env.get("SUPABASE_URL") or "").rstrip("/")
    chave = (
        env.get("SUPABASE_SERVICE_ROLE_KEY")
        or env.get("SUPABASE_SERVICE_KEY")
        or env.get("SUPABASE_ANON_KEY")
        or ""
    )

    base_publica = url_publica_base(env, supabase_url)
    destino = (args.destino or "global").strip()
    eh_global = destino.lower() == "global"
    config_id = "app_latest" if eh_global else f"app_update_{destino}"

    versao_codigo = ler_versao_do_codigo()
    versao = (args.versao or versao_codigo or "").strip().replace("!", "")
    if not versao_valida(versao):
        log(f"❌ Versão inválida: {versao!r} (use algo como 1.0.61)")
        return 2
    versao_publicada = f"!{versao}" if args.force else versao

    titulo("PUBLICAR TUDO — SISTEMA ÊXODO")
    log(f"  Destino ........ {config_id} ({'TODAS as empresas' if eh_global else 'só esta empresa'})")
    log(f"  Versão ......... {versao_publicada}")
    log(f"  Versão no código {versao_codigo}")
    log(f"  Notas .......... {args.notas.strip() or '(nenhuma)'}")
    log(f"  Simulação ...... {'SIM (nada é enviado)' if args.simular else 'não'}")
    if base_publica != supabase_url:
        log(f"  Link p/ cliente  {base_publica} (o .env aponta para o Kong local)")
    log()

    if not supabase_url or not chave:
        log("❌ Faltam SUPABASE_URL / chave no .env")
        return 2

    # Trava de downgrade acidental -------------------------------------
    # Publicar uma versão menor que a já publicada manda os clientes VOLTAREM,
    # e a publicação anterior (que continua na nuvem) os manda subir de novo:
    # é o vaivém de atualização. Só passa com --force, que é a ordem explícita
    # de voltar atrás.
    atual = versao_publicada_atual(supabase_url, chave, config_id)
    if atual:
        log(f"  Publicado hoje .. {atual}")
    if atual and not args.force and comparar_versoes(versao, atual) < 0:
        log(
            f"❌ {versao} é MENOR que a versão já publicada ({atual}) em {config_id}.\n"
            f"   Isso faria os clientes voltarem de versão e entrarem em vaivém.\n"
            f"   Se for mesmo um rollback, repita com --force."
        )
        return 2

    # 1. Bump das versões ------------------------------------------------
    if versao != versao_codigo:
        alterados = gravar_versao_no_codigo(versao)
        log(f"✏️  Versão atualizada em: {', '.join(alterados) or '(nada a mudar)'}")
    else:
        log("✏️  Versão do código já é a publicada.")

    # 2. Build do Windows ------------------------------------------------
    if args.sem_build_windows:
        log("▶ Build do Windows: reaproveitando o atual (--sem-build-windows)")
    else:
        ok, erro = rodar(["flutter", "build", "windows", "--release"], "Build do Windows")
        if not ok:
            log(f"❌ {erro}")
            return 1

    # 2b. O programa compilado é MESMO da versão que se vai publicar? -----
    # Publicar o rótulo novo com um `app.so` velho é o que faz o cliente baixar,
    # instalar, continuar se identificando com a versão antiga e pedir
    # atualização outra vez — sem parar. Publique só o que confere.
    if not args.simular and not binario_confere_versao(BASE_DIR, versao):
        log(
            f"❌ O programa em build\\windows\\x64\\runner\\Release\\data\\app.so "
            f"não é da versão {versao}.\n"
            f"   Rode o build sem pular Windows (a versão do código agora é "
            f"{ler_versao_do_codigo()}) e publique de novo."
        )
        return 1
    if not args.simular:
        log(f"✓ app.so confere com a versão {versao}")

    # 3. Pacote .zip -----------------------------------------------------
    nome_arquivo = nome_pacote(versao)
    caminho_zip = os.path.join(BASE_DIR, nome_arquivo)
    try:
        empacotar_programa(BASE_DIR, caminho_zip, migracoes_dir=PASTA_MIGRACOES)
    except FileNotFoundError as erro:
        log(f"❌ {erro}")
        return 1
    tamanho_mb = os.path.getsize(caminho_zip) / 1024 / 1024
    log(f"📦 Pacote: {nome_arquivo} ({tamanho_mb:.1f} MB)")

    # 4. Build do site ---------------------------------------------------
    if args.sem_build_web:
        log("▶ Build do site: pulado (--sem-build-web)")
    else:
        temporario, guardadas = guardar_extras_do_site()
        ok, erro = rodar(["flutter", "build", "web", "--release"], "Build do site (web)")
        devolvidas = devolver_extras_do_site(temporario, guardadas)
        if not ok:
            log(f"❌ {erro}")
            if devolvidas:
                log(f"   (pastas do site restauradas: {', '.join(devolvidas)})")
            return 1
        if devolvidas:
            log(f"   pastas restauradas no site: {', '.join(devolvidas)}")
        json_versao = os.path.join(PASTA_WEB, "version.json")
        if os.path.exists(json_versao):
            with open(json_versao, "r", encoding="utf-8") as f:
                log(f"   site agora reporta: {f.read().strip()}")

    # 5. Upload + registro ----------------------------------------------
    if args.simular:
        log("▶ Simulação: upload e gravação na nuvem NÃO foram feitos.")
        log(f"   (seria {base_publica}/storage/v1/object/public/{BUCKET}/{nome_arquivo})")
        log(f"   (seria bridge_config {config_id} = {versao_publicada})")
        return 0

    try:
        url_publica = enviar_pacote(
            supabase_url, chave, caminho_zip, nome_arquivo, base_publica
        )
        log(f"📤 Pacote no ar: {url_publica}")
        if enviar_notas(
            supabase_url,
            {
                "Authorization": f"Bearer {chave}",
                "apikey": chave,
                "x-upsert": "true",
                "Content-Type": "text/plain",
            },
            BUCKET,
            versao,
            args.notas,
        ):
            log("📝 Detalhes da versão enviados.")
        linha = gravar_publicacao(
            supabase_url, chave, config_id, versao_publicada, url_publica
        )
        log(f"✅ Nuvem: {linha.get('id')} = {linha.get('version')}")
    except Exception as erro:
        log(f"❌ {erro}")
        return 1

    registrar_historico(
        BASE_DIR,
        versao,
        args.notas,
        "TODAS as empresas" if eh_global else f"empresa {destino}",
    )

    log()
    titulo("PRONTO")
    log("  Desktop: os clientes baixam no próximo boot:")
    log(f"    {config_id} = {versao_publicada}")
    log("  Site: o build novo já está em build/web (o portal serve de lá).")
    log("    Se a página mostrar a versão antiga, Ctrl+Shift+R no navegador.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
