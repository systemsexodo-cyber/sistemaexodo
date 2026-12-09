#!/usr/bin/env python3
"""Portal + API na MESMA origem, servidos pelo Funnel do Tailscale.

POR QUE ISSO EXISTE
-------------------
O site publicado no Firebase (https://exodosystems-1541d.web.app) chamava a
Data API da nuvem local em https://exodosystems.tail9b4943.ts.net/rest/v1.
Nos aparelhos com Tailscale esse hostname resolve para um endereco da rede
local (100.x). A partir do Chrome 142 a permissao "Local Network Access" faz o
navegador BLOQUEAR esse tipo de requisicao (site publico -> endereco local):

    blocked by CORS policy: Permission was denied for this request to
    access the `local` address space.

Resultado: o app abria, mas TODAS as listas ficavam vazias.

A CORRECAO
----------
Este servidor entrega o build web e a API no MESMO host do Funnel:

    https://exodosystems.tail9b4943.ts.net/            -> build/web
    https://exodosystems.tail9b4943.ts.net/rest/v1/... -> Kong :8001

Como a pagina e a API passam a ter a mesma origem, nao existe mais a mudanca
"publico -> local": o navegador nao bloqueia e o CORS deixa de ser necessario.

USO
---
    python scripts/portal_nuvem.py                # porta 8090, sem console
    pythonw scripts/portal_nuvem.py               # idem, sem janela (logon)

O `INICIAR_FUNNEL_SUPABASE.bat` sobe este servidor no logon e aponta o Funnel
HTTPS para ele (a porta 10000 do Postgres continua igual).
"""

from __future__ import annotations

import argparse
import gzip
import http.client
import json
import mimetypes
import os
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit, parse_qs

# Prefixos do Supabase que devem ir para o Kong local. Todo o resto e portal.
PREFIXOS_API = (
    "/rest/v1",
    "/auth/v1",
    "/storage/v1",
    "/realtime/v1",
    "/functions/v1",
)

# Cabecalhos hop-by-hop: nao podem ser repassados entre conexoes.
HOP_BY_HOP = {
    "connection",
    "keep-alive",
    "proxy-authenticate",
    "proxy-authorization",
    "te",
    "trailers",
    "transfer-encoding",
    "upgrade",
    "host",
}

TIPOS_EXTRAS = {
    ".js": "text/javascript; charset=utf-8",
    ".mjs": "text/javascript; charset=utf-8",
    ".wasm": "application/wasm",
    ".json": "application/json; charset=utf-8",
    ".otf": "font/otf",
    ".ttf": "font/ttf",
    ".woff": "font/woff",
    ".woff2": "font/woff2",
    ".svg": "image/svg+xml",
    ".env": "text/plain; charset=utf-8",
    ".map": "application/json; charset=utf-8",
    ".symbols": "text/plain; charset=utf-8",
}

# Arquivos que NUNCA podem ficar em cache: sem isso o navegador continua
# rodando um build antigo depois de uma atualizacao.
SEM_CACHE = {"index.html", "app.env", "flutter_bootstrap.js", "version.json"}

# Payloads menores que isto nao compensam o custo de comprimir/decomprimir.
TAMANHO_MINIMO_GZIP = 1024

# ============================================================================
# LOCAL POSTGRESQL CONNECTION (read from .env in project root or .env.neon)
# ============================================================================
_local_pg_pool = None
_local_pg_lock = threading.Lock()

def _base_supabase(env) -> str:
    """URL do PostgREST local, trocando `localhost` por `127.0.0.1`.

    O urllib do Windows tenta `::1` primeiro e espera ~2s pelo timeout antes de
    cair para IPv4: com `localhost` cada consulta do painel custava 2 segundos.
    """
    base = (env.get("SUPABASE_URL") or "http://127.0.0.1:8001").rstrip("/")
    if "//localhost:" in base:
        base = base.replace("//localhost:", "//127.0.0.1:")
    return base


def _parse_env(txt: str) -> dict:
    """Converte o texto de um .env num dicionario."""
    import re
    vals = {}
    for line in txt.splitlines():
        line = line.strip()
        if not line or line.startswith("#"): continue
        m = re.match(r'^([A-Z_][A-Z0-9_]*)=(.*)$', line)
        if m:
            k, v = m.groups()
            v = v.strip()
            if (v.startswith('"') and v.endswith('"')) or (v.startswith("'") and v.endswith("'")):
                v = v[1:-1]
            vals[k] = v
    return vals


def _ler_env_local() -> dict:
    """Le o .env da raiz do projeto (onde roda o app Windows)."""
    base = Path(__file__).resolve().parent.parent
    candidatos = [
        base / ".env",
        base / ".env.neon",
        base.parent / ".env",
        base.parent / ".env.neon",
    ]
    for arq in candidatos:
        if arq.is_file():
            try:
                vals = _parse_env(arq.read_text(encoding="utf-8"))
                if vals:
                    return vals
            except Exception:
                pass
    return {}


def _ler_env_arquivo(nome: str) -> dict:
    """Le um arquivo de ambiente especifico da raiz (ex.: `.env.neon`).

    `_ler_env_local` para no primeiro arquivo com valores; o Storage da nuvem
    precisa do `.env.neon` mesmo quando o `.env` existe.
    """
    base = Path(__file__).resolve().parent.parent
    for arq in (base / nome, base.parent / nome):
        if arq.is_file():
            try:
                return _parse_env(arq.read_text(encoding="utf-8"))
            except Exception:
                pass
    return {}

def _get_local_pg_dsn() -> str | None:
    """Monta a DSN do PostgreSQL local a partir do .env."""
    env = _ler_env_local()
    # Tentar DATABASE_URL primeiro
    for k in ("DATABASE_URL", "NEON_DATABASE_URL", "NEON_DATABASE_URL_UNPOOLED"):
        if env.get(k):
            return env[k]
    # Montar a partir das partes
    from urllib.parse import quote
    host = env.get("DB_HOST", "localhost")
    port = env.get("DB_PORT", "5432")
    name = env.get("DB_NAME", "exodo_db")
    user = env.get("DB_USER", "exodo_user")
    pwd = env.get("DB_PASSWORD", "ex@#$")
    # URL-encode password and user to handle special chars like #, @, etc.
    pwd_enc = quote(pwd, safe='')
    user_enc = quote(user, safe='')
    return f"postgresql://{user_enc}:{pwd_enc}@{host}:{port}/{name}"

_chave_api_cache: str | None = None

# Publicacao "tudo" (publicar_tudo.py) rodando em segundo plano: o build leva
# minutos, entao o painel dispara e acompanha o log em vez de esperar.
_publicacao_processo = None
_componente_processo = None

# Backup manual disparado pelo botao "Backup agora" do painel (mesmo esquema:
# processo em segundo plano + log proprio para o painel acompanhar).
_backup_processo = None


def _chave_api_publica() -> str:
    """Chave anonima do Supabase (a mesma que o app web ja carrega em app.env).

    O painel administrativo fala com o Kong pelo mesmo host do portal e nao
    envia cabecalho `apikey`; sem ele o Kong responde 401 e as listas (empresas
    etc.) ficam vazias. Injetamos a chave apenas quando o cliente nao mandou
    nenhuma, preservando o JWT de quem ja esta autenticado.
    """
    global _chave_api_cache
    if _chave_api_cache is None:
        env = _ler_env_local()
        _chave_api_cache = (
            env.get("SUPABASE_ANON_KEY")
            or env.get("SUPABASE_SERVICE_ROLE_KEY")
            or ""
        ).strip()
    return _chave_api_cache


def _ler_fim_do_log(caminho, quantas: int) -> list[str]:
    """Ultimas `quantas` linhas do arquivo de log, lendo so o fim.

    O log do portal passa de 600 MB; ler o arquivo inteiro para pegar as
    ultimas linhas segurava centenas de MB na memoria a cada refresh do painel.
    """
    try:
        if not caminho or not caminho.is_file():
            return []
        bloco = 256 * 1024
        pedaco = b""
        with open(caminho, "rb") as arquivo:
            arquivo.seek(0, 2)
            restante = arquivo.tell()
            while restante > 0 and pedaco.count(b"\n") <= quantas:
                ler = min(bloco, restante)
                restante -= ler
                arquivo.seek(restante)
                pedaco = arquivo.read(ler) + pedaco
                bloco = min(bloco * 2, 8 * 1024 * 1024)
        return pedaco.decode("utf-8", "replace").splitlines()[-quantas:]
    except OSError:
        return []


# ============================================================================
# STORAGE DA NUVEM — backups que já subiram (usado pelo painel da Central)
# ============================================================================
_storage_config_cache: tuple[str, str] | None = None


def _storage_config() -> tuple[str, str]:
    """Endereco e chave do Storage da nuvem.

    A nuvem pode estar no Supabase local (Funnel) ou no Supabase remoto. O
    endereco e resolvido na MESMA ordem que o app usa: `NEON_SUPABASE_*`,
    `NEON_DATA_API_URL` sem o `/rest/v1`, `SUPABASE_URL` e, por ultimo, o Kong
    desta maquina. Assim o painel mostra exatamente os arquivos que o app envia.
    """
    global _storage_config_cache
    if _storage_config_cache:
        return _storage_config_cache

    env = _ler_env_local()
    neon = _ler_env_arquivo(".env.neon")

    def pegar(*chaves: str) -> str:
        for fonte in (env, neon):
            for chave in chaves:
                valor = (fonte.get(chave) or "").strip()
                if valor:
                    return valor
        return ""

    base = pegar("NEON_SUPABASE_STORAGE_URL", "NEON_SUPABASE_URL")
    if not base:
        data_api = pegar("NEON_DATA_API_URL", "NEON_DATA_API_BASE_URL").rstrip("/")
        if data_api.endswith("/rest/v1"):
            data_api = data_api[: -len("/rest/v1")]
        base = data_api
    if not base:
        base = pegar("SUPABASE_URL") or "http://127.0.0.1:8001"
    base = base.rstrip("/").replace("//localhost:", "//127.0.0.1:")

    chave = pegar(
        "SUPABASE_SERVICE_ROLE_KEY",
        "SUPABASE_ANON_KEY",
        "NEON_SUPABASE_STORAGE_KEY",
        "NEON_SUPABASE_KEY",
        "NEON_DATA_API_KEY",
    )
    _storage_config_cache = (base, chave)
    return _storage_config_cache


def _storage_listar(bucket: str, prefixo: str = "", limite: int = 1000) -> list:
    """Lista uma "pasta" do bucket (mesma API que o app usa)."""
    import urllib.request
    from urllib.parse import quote

    base, chave = _storage_config()
    if not chave:
        raise RuntimeError("chave do Storage nao encontrada no .env/.env.neon")
    corpo = json.dumps({
        "prefix": prefixo,
        "limit": limite,
        "offset": 0,
        "sortBy": {"column": "name", "order": "asc"},
    }).encode("utf-8")
    req = urllib.request.Request(
        base + "/storage/v1/object/list/" + quote(bucket, safe=""),
        data=corpo,
        method="POST",
        headers={
            "apikey": chave,
            "Authorization": "Bearer " + chave,
            "Content-Type": "application/json",
        },
    )
    with urllib.request.urlopen(req, timeout=20) as resp:
        return json.loads(resp.read().decode("utf-8", "replace"))


def _storage_pastas(bucket: str) -> list:
    """Nomes das pastas (empresas) na raiz de um bucket."""
    itens = _storage_listar(bucket) or []
    pastas = []
    for item in itens:
        nome = str(item.get("name") or "")
        # Pasta: sem metadata e sem id. Arquivo: metadata com size/eTag.
        if nome and item.get("metadata") is None and item.get("id") is None:
            pastas.append(nome)
    return pastas


def _storage_arquivos(bucket: str, prefixo: str) -> list:
    """Arquivos de uma pasta: nome, bytes e data de envio."""
    itens = _storage_listar(bucket, prefixo.rstrip("/") + "/") or []
    arquivos = []
    for item in itens:
        nome = str(item.get("name") or "")
        meta = item.get("metadata")
        if not nome or meta is None:
            continue
        arquivos.append({
            "nome": nome,
            "bytes": int(meta.get("size") or 0),
            # `updated_at` primeiro: o upload usa upsert, então reenviar o
            # mesmo nome atualiza a data sem trocar o `created_at`.
            "enviado_em": item.get("updated_at") or item.get("created_at"),
        })
    return arquivos


def _resumo_backups_nuvem() -> dict:
    """O que ja subiu para o Storage: por empresa e backup completo do banco.

    Le os buckets `dumps` (arquivos .dump e .sql por empresa, mais a pasta
    `_banco_completo`) e `backups` (JSON por empresa). Devolve os totais, o
    ultimo envio de cada empresa e a lista dos backups completos — e o que o
    card "Backups na Nuvem" do painel mostra.
    """
    from concurrent.futures import ThreadPoolExecutor
    from datetime import datetime, timezone

    avisos: list[str] = []
    empresas: dict[str, dict] = {}
    completos: list[dict] = []

    def info(empresa_id: str) -> dict:
        return empresas.setdefault(empresa_id, {
            "empresa_id": empresa_id,
            "dumps": 0,
            "sql": 0,
            "json": 0,
            "bytes": 0,
            "ultimo_envio": None,
            "ultimo_arquivo": None,
        })

    # Extensao -> campo do resumo (o app grava .dump e .sql em `dumps` e o
    # backup JSON em `backups`).
    campos = {"dump": "dumps", "sql": "sql", "json": "json"}

    def registrar(empresa_id: str, arquivos: list, tipos: tuple) -> None:
        item = info(empresa_id)
        for arq in arquivos:
            nome = arq["nome"].lower()
            for tipo in tipos:
                if not nome.endswith("." + tipo):
                    continue
                item[campos[tipo]] += 1
                item["bytes"] += arq["bytes"]
                quando = arq["enviado_em"] or ""
                if quando and (item["ultimo_envio"] is None or quando > item["ultimo_envio"]):
                    item["ultimo_envio"] = quando
                    item["ultimo_arquivo"] = arq["nome"]
                break

    def ler_empresas(bucket: str, tipos: tuple) -> None:
        try:
            pastas = [p for p in _storage_pastas(bucket) if p != "_banco_completo"]
        except Exception as e:
            avisos.append("bucket '%s': %s" % (bucket, e))
            return
        if not pastas:
            return
        with ThreadPoolExecutor(max_workers=6) as pool:
            resultados = list(pool.map(
                lambda p: (p, _storage_arquivos(bucket, p)),
                pastas,
            ))
        for empresa_id, arquivos in resultados:
            registrar(empresa_id, arquivos, tipos)

    ler_empresas("dumps", ("dump", "sql"))
    ler_empresas("backups", ("json",))

    try:
        arquivos_completos = _storage_arquivos("dumps", "_banco_completo")
        completos = sorted(
            arquivos_completos,
            key=lambda a: a["enviado_em"] or "",
            reverse=True,
        )[:10]
    except Exception as e:
        avisos.append("pasta 'dumps/_banco_completo': %s" % e)

    lista = sorted(
        empresas.values(),
        key=lambda e: e["ultimo_envio"] or "",
        reverse=True,
    )
    total_bytes = sum(e["bytes"] for e in lista)
    total_arquivos = sum(e["dumps"] + e["sql"] + e["json"] for e in lista)
    ultimos = [e["ultimo_envio"] for e in lista if e["ultimo_envio"]]

    env = _ler_env_local()
    try:
        intervalo = int((env.get("BACKUP_COMPLETO_NUVEM_HORAS") or "24").strip() or 24)
    except ValueError:
        intervalo = 24

    return {
        "sucesso": bool(lista or completos),
        "verificado_em": datetime.now(timezone.utc).isoformat(),
        "empresas": lista,
        "backups_completos": completos,
        "totais": {
            "arquivos": total_arquivos,
            "bytes": total_bytes,
            "ultimo_envio": max(ultimos) if ultimos else None,
            "empresas": len(lista),
        },
        "intervalo_completo_horas": intervalo,
        "avisos": avisos,
    }


def _get_local_pg_conn(dados: dict | None = None):
    """Retorna uma conexao psycopg2.

    Sem `dados`, conecta no PostgreSQL local desta maquina (via .env).
    Com `dados` (host/port/banco/usuario/senha), conecta no banco de outro
    cliente - e assim que a Central abre o banco de uma loja pela internet.
    """
    global _local_pg_pool
    try:
        import psycopg2
    except ImportError:
        raise RuntimeError("psycopg2 nao instalado no ambiente do portal (pip install psycopg2-binary)")

    if dados:
        dsn = _dsn_de_parametros(dados)
        # Se a senha nao foi informada (ex.: conexao padrao/local), usa o DSN
        # completo do PostgreSQL local (que ja vem com usuario/senha do .env).
        sem_senha = not (dados.get("senha") or dados.get("password"))
        if sem_senha:
            dsn_local = _get_local_pg_dsn()
            if dsn_local:
                dsn = dsn_local
    else:
        dsn = _get_local_pg_dsn()
    if not dsn:
        raise RuntimeError("Nao foi possivel montar DSN do PostgreSQL (verifique .env)")
    # O DSN remoto ja foi montado acima por _dsn_de_parametros(dados). O bloco
    # antigo que ficava aqui referenciava `params_remotos`, variavel que nunca
    # existiu (NameError em toda query do painel: local/tables, local/columns,
    # local/query, migrations) e ainda imprimia a senha no log.
    return psycopg2.connect(dsn, connect_timeout=8)


def _dsn_de_parametros(dados: dict) -> str:
    """Monta DSN a partir dos campos informados no painel (conexao remota)."""
    from urllib.parse import quote
    host = (dados.get("host") or "localhost").strip()
    porta = str(dados.get("porta") or dados.get("port") or "5432").strip()
    banco = (dados.get("banco") or dados.get("dbname") or "exodo_db").strip()
    usuario = (dados.get("usuario") or dados.get("user") or "exodo_user").strip()
    senha = dados.get("senha") or dados.get("password") or ""
    senha_enc = quote(str(senha), safe="")
    usuario_enc = quote(str(usuario), safe="")
    return "postgresql://%s:%s@%s:%s/%s" % (usuario_enc, senha_enc, host, porta, banco)


def _execute_local_sql(sql: str, params: tuple = None, fetch: bool = True, limit: int = 1000, dados: dict | None = None):
    """Executa SQL (local ou remoto) e retorna resultado como lista de dicts."""
    conn = _get_local_pg_conn(dados)
    try:
        conn.autocommit = True  # Para SELECTs e DDLs simples
        with conn.cursor() as cur:
            # Só passa `params` quando existem: com uma tupla vazia o psycopg2
            # trata a SQL como paramétrica e QUALQUER `%` (ex.: LIKE '%texto%')
            # vira placeholder — a consulta do painel quebrava com erro 500.
            if params:
                cur.execute(sql, params)
            else:
                cur.execute(sql)
            if fetch and cur.description:
                cols = [d[0] for d in cur.description]
                rows = cur.fetchmany(limit)
                return [dict(zip(cols, r)) for r in rows]
            return {"affected_rows": cur.rowcount}
    finally:
        conn.close()

def _proxy_get(caminho: str, headers: dict):
    """GET simples para o Kong/PostgREST (chave de servico)."""
    conexao = http.client.HTTPConnection(ServidorPortal.api_host, ServidorPortal.api_port, timeout=60)
    conexao.request("GET", caminho, headers=headers)
    resposta = conexao.getresponse()
    dados = resposta.read()
    conexao.close()
    return resposta.status, dados


def _get_local_tables(schema: str = "public", dados: dict | None = None) -> list:
    """Lista tabelas de um banco (local ou remoto)."""
    sql = """
        SELECT table_name FROM information_schema.tables
        WHERE table_schema = %s AND table_type = 'BASE TABLE'
        ORDER BY table_name
    """
    return _execute_local_sql(sql, (schema,), fetch=True, dados=dados)

def _get_table_columns(table: str, schema: str = "public", dados: dict | None = None) -> list:
    """Lista colunas de uma tabela (local ou remoto)."""
    sql = """
        SELECT column_name, data_type, is_nullable, column_default
        FROM information_schema.columns
        WHERE table_schema = %s AND table_name = %s
        ORDER BY ordinal_position
    """
    return _execute_local_sql(sql, (schema, table), fetch=True, dados=dados)


# ---------------------------------------------------------------------------
# EDICAO GENERICA DE TABELAS (painel: listar/editar/inserir/excluir linhas)
#
# Todo nome de tabela/coluna passa por _identificador_valido() e entra na SQL
# como psycopg2.sql.Identifier (aspas duplas), nunca como texto colado: um
# nome inventado nao vira SQL injetado. Os VALORES entram sempre por %s.
# ---------------------------------------------------------------------------
import re as _re_mod
from psycopg2 import sql as _pg_sql

_TIPO_ID = _re_mod.compile(r"^[A-Za-z_][A-Za-z0-9_]{0,62}$")

# Tipos em que string vazia deve virar NULL (nos demais, "" e um valor legitimo).
_TIPOS_VAZIO_NULO = (
    "integer", "bigint", "smallint", "numeric", "real", "double precision",
    "decimal", "money", "boolean", "date", "timestamp without time zone",
    "timestamp with time zone", "time without time zone", "time with time zone",
    "uuid", "json", "jsonb",
)


def _identificador_valido(nome) -> bool:
    """Nome de tabela/schema/coluna seguro para virar identificador SQL."""
    return bool(nome) and bool(_TIPO_ID.match(str(nome)))


def _ref_tabela(table: str, schema: str = "public") -> "psycopg2.sql.Identifier":
    """Identificador seguro `schema.tabela` (so entra apos validacao)."""
    if not _identificador_valido(table) or not _identificador_valido(schema):
        raise ValueError("Nome de tabela invalido: %r" % (table,))
    return _pg_sql.Identifier(schema, table)


def _ref_coluna(nome: str) -> "psycopg2.sql.Identifier":
    if not _identificador_valido(nome):
        raise ValueError("Nome de coluna invalido: %r" % (nome,))
    return _pg_sql.Identifier(nome)


def _colunas_pk(table: str, schema: str = "public", dados: dict | None = None) -> list:
    """Colunas da PRIMARY KEY da tabela (vazio = nao da para editar/excluir)."""
    sql = """
        SELECT kcu.column_name
        FROM information_schema.table_constraints tc
        JOIN information_schema.key_column_usage kcu
          ON tc.constraint_name = kcu.constraint_name
         AND tc.table_schema = kcu.table_schema
        WHERE tc.table_schema = %s AND tc.table_name = %s
          AND tc.constraint_type = 'PRIMARY KEY'
        ORDER BY kcu.ordinal_position
    """
    linhas = _execute_local_sql(sql, (schema, table), fetch=True, dados=dados)
    return [l["column_name"] for l in linhas]


def _normalizar_valor(tipo: str, valor):
    """Converte o JSON vindo do painel no valor que o banco aceita."""
    if valor is None:
        return None
    if isinstance(valor, str):
        if valor == "" and (tipo or "").lower() in _TIPOS_VAZIO_NULO:
            return None
        if (tipo or "").lower() in ("json", "jsonb"):
            # String JSON crua (o painel manda texto editado): passa adiante.
            return valor
        return valor
    if isinstance(valor, bool):
        return valor
    if isinstance(valor, (int, float)):
        return valor
    if isinstance(valor, (dict, list)):
        # jsonb/json recebe objeto direto; os demais tipos pedem texto.
        if (tipo or "").lower() in ("json", "jsonb"):
            import json as _json
            return _json.dumps(valor, ensure_ascii=False)
        import json as _json
        return _json.dumps(valor, ensure_ascii=False)
    return str(valor)


# ---------------------------------------------------------------------------
# CONEXOES SALVAS (para abrir o banco de cada loja/cliente pela Central)
# ---------------------------------------------------------------------------
CONEXOES_ARQUIVO = Path(__file__).resolve().parent.parent / "tool" / "central_conexoes.json"


def _ler_conexoes() -> list:
    try:
        if CONEXOES_ARQUIVO.is_file():
            dados = json.loads(CONEXOES_ARQUIVO.read_text(encoding="utf-8"))
            if isinstance(dados, list):
                return dados
    except Exception:
        pass
    return []


def _salvar_conexoes(lista: list) -> None:
    CONEXOES_ARQUIVO.parent.mkdir(parents=True, exist_ok=True)
    CONEXOES_ARQUIVO.write_text(
        json.dumps(lista, ensure_ascii=False, indent=2), encoding="utf-8"
    )


def _dados_conexao(fonte: dict | None) -> dict | None:
    """Normaliza os dados de conexao vindos do painel.

    Retorna None quando nao foi informado nada (usa o banco local do .env).
    """
    if not fonte:
        return None
    chaves = ("host", "porta", "banco", "usuario", "senha", "port", "dbname", "user", "password", "nome")
    if not any(fonte.get(k) for k in chaves):
        return None
    dados = {
        "host": fonte.get("host") or "localhost",
        "porta": str(fonte.get("porta") or fonte.get("port") or "5432"),
        "banco": fonte.get("banco") or fonte.get("dbname") or "exodo_db",
        "usuario": fonte.get("usuario") or fonte.get("user") or "exodo_user",
        "senha": fonte.get("senha") if fonte.get("senha") is not None else (fonte.get("password") or ""),
    }
    if not dados["senha"]:
        # Se so veio o nome de uma conexao salva, busca a senha guardada.
        nome = (fonte.get("nome") or "").strip()
        if nome:
            for salva in _ler_conexoes():
                if (salva.get("nome") or "").strip().lower() == nome.lower():
                    dados.update({k: salva.get(k, dados[k]) for k in ("host", "porta", "banco", "usuario", "senha")})
                    break
    return dados


def _conn_de_query(query: str) -> dict | None:
    """Le os dados de conexao da query string (GET)."""
    q = parse_qs(query)
    simples = {k: v[0] for k, v in q.items() if v}
    if simples.get("conexao"):
        simples["nome"] = simples["conexao"]
    return _dados_conexao(simples)


def _mascarar_conexao(c: dict) -> dict:
    copia = dict(c)
    if copia.get("senha"):
        copia["senha"] = "****"
    copia["tem_senha"] = bool(c.get("senha"))
    return copia


MIGRACOES_DIR = Path(__file__).resolve().parent.parent / "scripts" / "migrations"


def _arquivos_migracao() -> list:
    """Lista (versao, caminho) dos .sql de scripts/migrations."""
    import re as _re
    arquivos = []
    for f in sorted(MIGRACOES_DIR.glob("*.sql")):
        casou = _re.match(r"^(\d+)", f.name)
        if casou:
            arquivos.append((int(casou.group(1)), f))
    return arquivos


def _aplicar_migracoes(conn_dados: dict | None, arquivos: list, forcar: bool = False) -> dict:
    """Aplica as migrations no banco indicado e devolve o resultado.

    Cada arquivo roda numa transacao e e registrado em public.schema_migrations
    (o mesmo controle que o app usa no boot). Na primeira falha para, para nao
    aplicar uma versao fora de ordem.
    """
    resultados = []
    conn = _get_local_pg_conn(conn_dados)
    try:
        conn.autocommit = False
        # Os .sql de scripts/migrations sao UTF-8 e tem acentos/setas. Sem isto
        # o psycopg2 usa a codificacao do Windows (cp1252) e o execute morre com
        # UnicodeEncodeError em TODO cliente.
        try:
            conn.set_client_encoding("UTF8")
        except Exception:
            pass
        with conn.cursor() as cur:
            cur.execute(
                "CREATE TABLE IF NOT EXISTS public.schema_migrations ("
                "versao integer NOT NULL PRIMARY KEY, "
                "nome text NOT NULL, "
                "aplicado_em timestamp with time zone DEFAULT now())"
            )
            cur.execute("SELECT versao FROM public.schema_migrations")
            aplicadas = {int(r[0]) for r in cur.fetchall()}
        conn.commit()
        for numero, arquivo in arquivos:
            if numero in aplicadas and not forcar:
                resultados.append({
                    "versao": numero, "arquivo": arquivo.name,
                    "aplicada": False, "pulada": True,
                })
                continue
            try:
                sql = arquivo.read_text(encoding="utf-8")
                with conn.cursor() as cur:
                    cur.execute(sql)
                    cur.execute(
                        "INSERT INTO public.schema_migrations (versao, nome) "
                        "VALUES (%s, %s) ON CONFLICT (versao) DO NOTHING",
                        (numero, arquivo.name),
                    )
                conn.commit()
                aplicadas.add(numero)
                resultados.append({
                    "versao": numero, "arquivo": arquivo.name,
                    "aplicada": True,
                })
            except Exception as e:
                conn.rollback()
                resultados.append({
                    "versao": numero, "arquivo": arquivo.name,
                    "aplicada": False, "erro": str(e)[:300],
                })
                break  # mantem a ordem: nao pula para a proxima
    finally:
        conn.close()
    return {
        "sucesso": not any(r.get("erro") for r in resultados),
        "resultados": resultados,
        "aplicadas": [r["versao"] for r in resultados if r.get("aplicada")],
        "puladas": [r["versao"] for r in resultados if r.get("pulada")],
    }


def _tipo_compresseivel(tipo: str) -> bool:
    """True para tipos textuais (vale comprimir); False para binarios que ja
    vem compactados (imagem, midia), onde so gastaria CPU.
    """
    t = tipo.lower().split(";")[0].strip()
    if t.startswith("text/"):
        return True
    return t in (
        "application/javascript",
        "application/json",
        "application/manifest+json",
        "application/wasm",
        "image/svg+xml",
        "font/otf",
        "font/ttf",
        "font/woff",
    )


def _comprimir_se_vale_a_pena(
    dados: bytes, tipo: str, aceita_gzip: bool, ja_codificado: str | None
) -> tuple[bytes, bool]:
    """Comprime payload de texto quando faz sentido.

    Devolve (dados_finais, comprimido). Nao mexe em resposta que ja veio
    codificada (o remetente ja cuidou disso) e so troca quando o resultado
    fica realmente menor.

    POR QUE ISSO EXISTE: o `main.dart.js` tem ~11 MB e o Funnel do Tailscale
    nao comprime. Sem gzip o celular fora da loja fica preso numa tela preta
    esperando o bundle inteiro baixar.
    """
    if ja_codificado:
        return dados, False
    if not aceita_gzip or len(dados) < TAMANHO_MINIMO_GZIP:
        return dados, False
    if not _tipo_compresseivel(tipo):
        return dados, False
    compactado = gzip.compress(dados, 6)
    if len(compactado) >= len(dados):
        return dados, False
    return compactado, True


# Comprimir o main.dart.js (~11 MB) custa ~0,6 s de CPU por acesso. Guardamos
# o resultado por arquivo para nao recomprimir a cada visitante; invalida so
# quando o proprio arquivo muda (mtime/tamanho).
_cache_gzip: dict[str, tuple[int, int, bytes]] = {}


def _comprimir_arquivo(
    arquivo: Path, dados: bytes, tipo: str, aceita_gzip: bool
) -> tuple[bytes, bool]:
    """Igual [_comprimir_se_vale_a_pena], mas memoriza por arquivo."""
    if not aceita_gzip:
        return dados, False
    try:
        st = arquivo.stat()
        chave = str(arquivo.resolve())
        mtime, tamanho = st.st_mtime_ns, st.st_size
    except OSError:
        return _comprimir_se_vale_a_pena(dados, tipo, aceita_gzip, None)

    guardado = _cache_gzip.get(chave)
    if guardado is not None and guardado[0] == mtime and guardado[1] == tamanho:
        return guardado[2], True

    comprimido, ok = _comprimir_se_vale_a_pena(dados, tipo, aceita_gzip, None)
    if ok:
        if len(_cache_gzip) > 64:
            _cache_gzip.clear()
        _cache_gzip[chave] = (mtime, tamanho, comprimido)
    return comprimido, ok


# ── Servicos do servidor (botoes da Central) ────────────────────────────────
# A Central roda no mesmo processo deste portal, entao ela enxerga a maquina
# onde a nuvem vive. Cada botao aqui corresponde a um passo do "subir tudo":
# VM -> Kong/Postgres -> portal -> central -> sincronizador -> Funnel.
VBOXMANAGE = r"C:\\Program Files\\Oracle\\VirtualBox\\VBoxManage.exe"
TAILSCALE = r"C:\\Program Files\\Tailscale\\tailscale.exe"
VM_NUVEM = "Ubuntu-Supabase"
# O monitor da Central morava em F: e a pasta mudou para D: quando o disco
# trocou de letra. Em vez de fixar uma letra, procura a primeira copia que
# existir: o botao "Subir Central" continua funcionando depois de mover.
CENTRAL_MONITOR_CANDIDATOS = (
    r"D:\supabase-local\monitor_portal_nuvem.py",
    r"F:\supabase-local\monitor_portal_nuvem.py",
    r"C:\supabase-local\monitor_portal_nuvem.py",
)


def _achar_central_monitor() -> Path | None:
    """Caminho do monitor da Central (8091) neste computador, se existir."""
    for caminho in CENTRAL_MONITOR_CANDIDATOS:
        arquivo = Path(caminho)
        if arquivo.is_file():
            return arquivo
    return None
SINCRONIZADOR_EXE = r"C:\\SistemaExodo\\SincronizadorNuvem.exe"

# Regras do Funnel que o site/central/realtime precisam. Ficam aqui para o
# botao "Reparar Funnel" remontar tudo de uma vez (o .bat do Startup so
# reaplica duas delas).
FUNNEL_REGRAS = [
    ["--https=443", "http://127.0.0.1:8090"],
    ["--https=443", "--set-path=/central-nuvem", "http://127.0.0.1:8091"],
    ["--https=443", "--set-path=/central-servidor", "http://127.0.0.1:8090/central-servidor"],
    ["--tls-terminated-tcp=8443", "tcp://127.0.0.1:8001"],
    ["--tls-terminated-tcp=10000", "tcp://127.0.0.1:5434"],
]


def _porta_aberta(porta: int, host: str = "127.0.0.1", timeout: float = 1.0) -> bool:
    import socket
    try:
        with socket.create_connection((host, int(porta)), timeout=timeout):
            return True
    except OSError:
        return False


def _rodar_oculto(comando, timeout: int = 60):
    import subprocess
    try:
        resultado = subprocess.run(
            comando, capture_output=True, text=True, timeout=timeout,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
        return resultado.returncode, ((resultado.stdout or "") + (resultado.stderr or "")).strip()
    except Exception as e:
        return 1, str(e)


def _processo_rodando(nome_exe: str) -> bool:
    codigo, saida = _rodar_oculto(["tasklist", "/FI", "IMAGENAME eq " + nome_exe, "/NH"], 15)
    return codigo == 0 and nome_exe.lower() in (saida or "").lower()


def _estado_vm() -> str:
    codigo, saida = _rodar_oculto([VBOXMANAGE, "showvminfo", VM_NUVEM, "--machinereadable"], 30)
    if codigo != 0:
        return "nao encontrada"
    for linha in saida.splitlines():
        if linha.startswith("VMState="):
            return linha.split("=", 1)[1].strip().strip('"')
    return "desconhecido"


def _status_funnel() -> dict:
    codigo, saida = _rodar_oculto([TAILSCALE, "funnel", "status"], 30)
    if codigo != 0:
        return {"ok": False, "detalhe": "tailscale nao respondeu (deslogado?)", "bruto": saida[:400]}
    faltando = []
    if "/central-nuvem" not in saida:
        faltando.append("/central-nuvem")
    if "/central-servidor" not in saida:
        faltando.append("/central-servidor")
    if ":8443" not in saida:
        faltando.append("tcp 8443 (realtime)")
    if ":10000" not in saida:
        faltando.append("tcp 10000 (Postgres)")
    if faltando:
        return {"ok": False, "detalhe": "faltando: " + ", ".join(faltando), "bruto": saida[:400]}
    return {"ok": True, "detalhe": "4 regras ativas", "bruto": saida[:400]}


def _status_servicos() -> dict:
    """Estado de cada peca do sistema, na ordem em que sobem."""
    estado_vm = _estado_vm()
    funnel = _status_funnel()
    itens = [
        {"chave": "vm", "nome": "VM da nuvem (VirtualBox)",
         "ok": estado_vm == "running", "detalhe": estado_vm,
         "acao": None if estado_vm == "running" else "subir_vm"},
        {"chave": "pg_local", "nome": "PostgreSQL local (5432)",
         "ok": _porta_aberta(5432), "detalhe": "porta 5432", "acao": None},
        {"chave": "kong", "nome": "Supabase API (8001)",
         "ok": _porta_aberta(8001), "detalhe": "porta 8001", "acao": "subir_vm"},
        {"chave": "pg_nuvem", "nome": "Postgres da nuvem (5434)",
         "ok": _porta_aberta(5434), "detalhe": "porta 5434", "acao": "subir_vm"},
        {"chave": "portal", "nome": "Portal / site (8090)",
         "ok": True, "detalhe": "porta 8090 (este processo)", "acao": None},
        {"chave": "central", "nome": "Central / monitor (8091)",
         "ok": _porta_aberta(8091), "detalhe": "porta 8091", "acao": "subir_central"},
        {"chave": "sinc", "nome": "Sincronizador",
         "ok": _processo_rodando("SincronizadorNuvem.exe"), "detalhe": "SincronizadorNuvem.exe",
         "acao": "subir_sincronizador"},
        {"chave": "funnel", "nome": "Funnel (site publico)",
         "ok": funnel["ok"], "detalhe": funnel["detalhe"], "acao": "reparar_funnel"},
    ]
    return {"sucesso": True, "itens": itens, "todos_ok": all(i["ok"] for i in itens)}


# ============================================================================
# MENSALIDADES, PAGAMENTOS E LICENCAS (Portal Administrativo)
# ============================================================================
_OFFLINE_SEGREDO = bytes.fromhex(
    "650f736c0e4bb27c2673aa00ddeff3376fb0ec72e275afdc695b207ac3857d48"
)
_OFFLINE_ALFABETO = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
_OFFLINE_MAX_DIAS = 30
_HISTORICO_MAX_REGISTROS = 36
_HISTORICO_CAMPOS = ("competencia", "valor", "pagamento_id", "pago_em", "origem")


def _sp_now():
    from datetime import datetime, timedelta, timezone
    try:
        from zoneinfo import ZoneInfo
        return datetime.now(ZoneInfo("America/Sao_Paulo"))
    except Exception:
        return datetime.now(timezone(timedelta(hours=-3)))


def _competencia_atual_sp() -> str:
    agora = _sp_now()
    return f"{agora.year:04d}-{agora.month:02d}"


def _supabase_admin_cfg() -> tuple[str, dict]:
    env = _ler_env_local()
    chave = (
        env.get("SUPABASE_SERVICE_ROLE_KEY")
        or env.get("SUPABASE_ANON_KEY")
        or ""
    ).strip()
    if not chave:
        raise RuntimeError("Sem SUPABASE_SERVICE_ROLE_KEY no .env do servidor.")
    base = _base_supabase(env)
    cabecalhos = {
        "apikey": chave,
        "Authorization": "Bearer " + chave,
        "Accept": "application/json",
    }
    return base, cabecalhos


def _supabase_rest(
    base: str,
    cabecalhos: dict,
    caminho: str,
    metodo: str = "GET",
    payload=None,
    prefer: str | None = None,
    timeout: int = 20,
):
    import urllib.request

    headers = dict(cabecalhos)
    data = None
    if payload is not None:
        headers["Content-Type"] = "application/json"
        data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    if prefer:
        headers["Prefer"] = prefer
    req = urllib.request.Request(
        base + caminho,
        data=data,
        method=metodo,
        headers=headers,
    )
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        bruto = resp.read().decode("utf-8", "replace")
        return json.loads(bruto) if bruto.strip() else None


def _parse_configuracoes(bruto) -> dict:
    if isinstance(bruto, dict):
        return dict(bruto)
    if isinstance(bruto, str) and bruto.strip():
        try:
            decodificado = json.loads(bruto)
            if isinstance(decodificado, dict):
                return decodificado
        except Exception:
            pass
    return {}


def _parse_float_positivo(valor) -> float | None:
    if valor is None or valor == "":
        return None
    try:
        num = float(str(valor).strip().replace(",", "."))
        if num > 0 and num == num:
            return round(num, 2)
    except (TypeError, ValueError):
        pass
    return None


def _dia_vencimento_configs(configs: dict) -> tuple[int | None, int | None]:
    """Retorna (dia_bruto, dia_efetivo_max_28) igual a licenca-instalacao/index.ts."""
    import re
    from datetime import datetime

    bruto = str(
        configs.get("data_cobranca") or configs.get("dataCobranca") or ""
    ).strip()
    if not bruto:
        return None, None
    dia = None
    m = re.match(r"^(\d{4})-(\d{1,2})-(\d{1,2})", bruto)
    if m:
        dia = int(m.group(3))
    else:
        try:
            dia = int(bruto)
        except ValueError:
            try:
                dia = datetime.fromisoformat(bruto.replace("Z", "+00:00")).day
            except Exception:
                dia = None
    if dia is None or dia <= 0:
        return None, None
    return dia, min(dia, 28)


def _competencia_necessaria_sp(configs: dict) -> str | None:
    _, dia_efetivo = _dia_vencimento_configs(configs)
    if dia_efetivo is None:
        return None
    hoje = _sp_now()
    ano, mes = hoje.year, hoje.month
    if hoje.day < dia_efetivo:
        mes -= 1
        if mes == 0:
            mes = 12
            ano -= 1
    return f"{ano:04d}-{mes:02d}"


def _ler_historico_mensalidade(configs: dict | None) -> list[dict]:
    bruto = (configs or {}).get("historico_pagamentos")
    if not isinstance(bruto, list):
        return []
    registros = []
    for item in bruto:
        if not isinstance(item, dict):
            continue
        reg = {}
        for campo in _HISTORICO_CAMPOS:
            if item.get(campo) is not None:
                reg[campo] = item[campo]
        comp = str(reg.get("competencia") or "").strip()
        if not comp:
            continue
        reg["competencia"] = comp
        registros.append(reg)
    return registros


def _chave_historico_mensalidade(reg: dict) -> str:
    pid = str(reg.get("pagamento_id") or "").strip()
    return f"pix:{pid}" if pid else f"manual:{reg.get('competencia', '')}"


def _registrar_historico_mensalidade(
    configs: dict,
    competencia: str,
    valor: float | None = None,
    pagamento_id: str | None = None,
    pago_em: str | None = None,
    origem: str = "manual",
) -> list[dict]:
    from datetime import datetime, timezone

    mes = competencia.strip()
    pid = (pagamento_id or "").strip()
    atuais = _ler_historico_mensalidade(configs)
    if not mes:
        return atuais
    chave_nova = f"pix:{pid}" if pid else f"manual:{mes}"
    filtrados = [r for r in atuais if _chave_historico_mensalidade(r) != chave_nova]
    novo = {
        "competencia": mes,
        "pago_em": (pago_em or "").strip() or datetime.now(timezone.utc).isoformat(),
        "origem": (origem or "manual").strip() or "manual",
    }
    if valor is not None and valor > 0:
        novo["valor"] = round(float(valor), 2)
    if pid:
        novo["pagamento_id"] = pid
    filtrados.append(novo)
    return filtrados[-_HISTORICO_MAX_REGISTROS:]


def _avancar_data_cobranca_se_passada(data_cobranca: str | None) -> str | None:
    import calendar
    import re
    from datetime import date

    texto = str(data_cobranca or "").strip()
    if not texto:
        return None
    m = re.match(r"^(\d{4})-(\d{2})-(\d{2})$", texto)
    if not m:
        return texto
    try:
        venc = date(int(m.group(1)), int(m.group(2)), int(m.group(3)))
    except ValueError:
        return texto
    dia_orig = venc.day
    hoje = _sp_now().date()
    while venc < hoje:
        ano = venc.year + (1 if venc.month == 12 else 0)
        mes = 1 if venc.month == 12 else venc.month + 1
        ultimo_dia = calendar.monthrange(ano, mes)[1]
        venc = date(ano, mes, min(dia_orig, ultimo_dia))
    return venc.isoformat()


def _avaliar_mensalidade_empresa(configs_bruto) -> dict:
    configs = _parse_configuracoes(configs_bruto)
    bloqueado = configs.get("bloqueado") is True or str(configs.get("bloqueado") or "").lower() == "true"
    status_pg = str(configs.get("status_pagamento") or configs.get("statusPagamento") or "pago").strip().lower()
    ultimo_mes = str(configs.get("ultimo_mes_pago") or "").strip()
    comp_atual = _competencia_atual_sp()
    comp_necessaria = _competencia_necessaria_sp(configs)
    dia_bruto, dia_efetivo = _dia_vencimento_configs(configs)
    valor_mensal = _parse_float_positivo(configs.get("valor_mensalidade") or configs.get("valorMensalidade"))
    data_inicio = str(configs.get("data_inicio") or configs.get("dataInicio") or "").strip() or None
    data_cobranca = str(configs.get("data_cobranca") or configs.get("dataCobranca") or "").strip() or None
    link_pagamento = str(configs.get("link_pagamento") or configs.get("linkPagamento") or "").strip() or None
    limite_dias_offline = configs.get("limite_dias_offline")
    historico = _ler_historico_mensalidade(configs)

    if bloqueado:
        em_dia, situacao, motivo = False, "bloqueada", "A empresa está bloqueada manualmente no portal."
    elif status_pg == "inadimplente":
        em_dia, situacao, motivo = False, "inadimplente", "A empresa está marcada como inadimplente."
    elif comp_necessaria:
        if not ultimo_mes or ultimo_mes < comp_necessaria:
            em_dia, situacao, motivo = False, "pendente", f"Mensalidade de {comp_necessaria} não confirmada."
        elif status_pg == "pendente" and ultimo_mes < comp_atual:
            em_dia, situacao, motivo = False, "pendente", f"Status pendente para {comp_atual}."
        else:
            em_dia, situacao, motivo = True, "em_dia", f"Em dia (competência {ultimo_mes} confirmada)."
    else:
        if status_pg == "pago" and ultimo_mes:
            em_dia, situacao, motivo = True, "em_dia", f"Em dia (competência {ultimo_mes} confirmada)."
        else:
            em_dia, situacao, motivo = False, "sem_vencimento", "Vencimento não configurado / mensalidade não confirmada."

    return {
        "em_dia": em_dia,
        "situacao": situacao,
        "motivo": motivo,
        "competencia_atual": comp_atual,
        "competencia_necessaria": comp_necessaria,
        "dia_vencimento": dia_bruto,
        "dia_efetivo": dia_efetivo,
        "ultimo_mes_pago": ultimo_mes or None,
        "status_pagamento": status_pg,
        "bloqueado": bloqueado,
        "valor_mensalidade": valor_mensal,
        "data_inicio": data_inicio,
        "data_cobranca": data_cobranca,
        "link_pagamento": link_pagamento,
        "limite_dias_offline": limite_dias_offline,
        "historico": historico,
    }


def _gerar_codigo_offline(machine_id: str, dias: int | None = None, ate: str | None = None) -> dict:
    import hashlib
    import hmac
    import re
    from datetime import datetime, timedelta, timezone

    mid = "".join(ch for ch in str(machine_id or "").lower() if ch in "0123456789abcdef")
    if not re.fullmatch(r"[a-f0-9]{64}", mid):
        raise RuntimeError("ID do computador inválido: informe os 64 caracteres hexadecimais.")

    epoca = datetime(2020, 1, 1, tzinfo=timezone.utc)
    agora = datetime.now(timezone.utc)

    if ate and str(ate).strip():
        m = re.fullmatch(r"(\d{4})-(\d{2})-(\d{2})", str(ate).strip())
        if not m:
            raise RuntimeError("Data inválida em 'até'. Use AAAA-MM-DD.")
        try:
            alvo = datetime(int(m.group(1)), int(m.group(2)), int(m.group(3)), tzinfo=timezone.utc)
        except ValueError as err:
            raise RuntimeError("Data inexistente em 'até'.") from err
        dia = (alvo - epoca).days
    else:
        d = 30 if dias is None else int(dias)
        if d < 1 or d > _OFFLINE_MAX_DIAS:
            raise RuntimeError(f"A validade deve ser de 1 a {_OFFLINE_MAX_DIAS} dias.")
        alvo = agora + timedelta(days=d)
        alvo_dia = datetime(alvo.year, alvo.month, alvo.day, tzinfo=timezone.utc)
        dia = (alvo_dia - epoca).days

    ultimo_instante = epoca + timedelta(days=dia + 1) - timedelta(milliseconds=1)
    import math
    dias_validade = math.ceil((ultimo_instante - agora).total_seconds() / 86400.0)
    if dias_validade < 1:
        raise RuntimeError("A data escolhida já venceu.")
    if dias_validade > _OFFLINE_MAX_DIAS + 1:
        raise RuntimeError(f"Validade máxima permitida é de {_OFFLINE_MAX_DIAS} dias à frente.")

    msg = f"EXODO-OFFLINE-V1|{mid}|{dia}".encode("utf-8")
    mac = hmac.new(_OFFLINE_SEGREDO, msg, hashlib.sha256).digest()[:5]
    valor = dia
    for b in mac:
        valor = (valor << 8) | b

    chars = ["0"] * 12
    for i in range(11, -1, -1):
        chars[i] = _OFFLINE_ALFABETO[valor & 31]
        valor >>= 5
    corpo = "".join(chars)
    codigo = f"EXO-OFF-{corpo[:6]}-{corpo[6:]}"
    return {
        "codigo": codigo,
        "machine_id": mid,
        "expira_em": ultimo_instante.isoformat(),
        "dias": dias_validade,
    }


# ============================================================================
# LICENCAS DE INSTALACAO (renovar maquina/empresa)
# ============================================================================
def _renovar_licencas_empresa(
    base: str,
    cabecalhos: dict,
    empresa_id: str | None = None,
    dias: int = 30,
    machine_id: str | None = None,
) -> list[dict]:
    """Acrescenta `dias` a licenca dos computadores (de uma empresa ou de uma
    maquina). Mantem a parte ja paga: se ainda faltam 10 dias, passam a 40.
    E o mesmo efeito do "Dar OK" no app, mas feito pelo portal."""
    import urllib.parse
    from datetime import datetime, timedelta, timezone

    mid = "".join(
        ch for ch in str(machine_id or "").lower() if ch in "0123456789abcdef"
    )
    eid = str(empresa_id or "").strip()
    if not mid and not eid:
        raise RuntimeError("Informe a empresa ou o ID do computador.")
    try:
        dias_int = int(dias)
    except (TypeError, ValueError):
        dias_int = 30
    if dias_int < 1 or dias_int > 3650:
        raise RuntimeError("A renovacao deve ser de 1 a 3650 dias.")

    consulta = (
        "/rest/v1/licencas_instalacao"
        "?select=machine_id,empresa_id,expira_em,renovacoes"
    )
    if mid:
        consulta += "&machine_id=eq." + urllib.parse.quote(mid, safe="")
    else:
        consulta += "&empresa_id=eq." + urllib.parse.quote(eid, safe="")

    try:
        linhas = _supabase_rest(base, cabecalhos, consulta) or []
    except Exception:
        return []

    agora = datetime.now(timezone.utc)
    renovadas = []
    for linha in linhas:
        mid_linha = str(linha.get("machine_id") or "")
        if not mid_linha:
            continue
        base_exp = agora
        try:
            atual = datetime.fromisoformat(
                str(linha.get("expira_em") or "").replace("Z", "+00:00")
            )
            if atual > base_exp:
                base_exp = atual
        except Exception:
            pass
        nova_exp = base_exp + timedelta(days=dias_int)
        try:
            renovacoes = int(linha.get("renovacoes") or 0) + 1
        except (TypeError, ValueError):
            renovacoes = 1
        _supabase_rest(
            base, cabecalhos,
            "/rest/v1/licencas_instalacao?machine_id=eq."
            + urllib.parse.quote(mid_linha, safe=""),
            metodo="PATCH",
            payload={
                "expira_em": nova_exp.isoformat(),
                "renovacoes": renovacoes,
                "bloqueada": False,
                "atualizada_em": agora.isoformat(),
            },
            prefer="return=minimal",
        )
        renovadas.append({
            "machine_id": mid_linha,
            "empresa_id": linha.get("empresa_id") or eid or None,
            "expira_em": nova_exp.isoformat(),
            "dias": dias_int,
            "renovacoes": renovacoes,
        })
    return renovadas


# ============================================================================
# CONCILIACAO AUTOMATICA DO PIX (Mercado Pago)
# ============================================================================
_PIX_ESTADO = {
    "token_configurado": False,
    "rodando": False,
    "ultima_conferencia": None,
    "ultimo_resultado": None,
    "pendentes": 0,
}
_PIX_LOCK = threading.Lock()


def _mp_token() -> str:
    """Token do Mercado Pago (conta que recebe as mensalidades)."""
    env = _ler_env_local()
    for chave in (
        "MERCADO_PAGO_ACCESS_TOKEN",
        "MERCADO_PAGO_TOKEN",
        "MP_ACCESS_TOKEN",
    ):
        valor = (env.get(chave) or os.environ.get(chave) or "").strip()
        if valor:
            return valor
    return ""


def _mp_get(caminho: str, token: str, timeout: int = 25) -> dict:
    import urllib.request

    req = urllib.request.Request(
        "https://api.mercadopago.com" + caminho,
        headers={
            "Authorization": "Bearer " + token,
            "Accept": "application/json",
        },
    )
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        bruto = resp.read().decode("utf-8", "replace")
        return json.loads(bruto) if bruto.strip() else {}


def _aplicar_pagamento_confirmado(
    base: str,
    cabecalhos: dict,
    empresa: dict,
    competencia: str,
    valor: float | None,
    origem: str = "mercado_pago",
    pagamento_id: str | None = None,
    pago_em: str | None = None,
) -> dict:
    """Grava a competencia paga na empresa (mesmo efeito do "Dar OK")."""
    import urllib.parse
    from datetime import datetime, timezone

    configs = _parse_configuracoes(empresa.get("configuracoes"))
    historico = _registrar_historico_mensalidade(
        configs,
        competencia=competencia,
        valor=valor,
        pagamento_id=pagamento_id,
        pago_em=pago_em,
        origem=origem,
    )
    configs["historico_pagamentos"] = historico
    configs["status_pagamento"] = "pago"
    configs["bloqueado"] = False
    atual_ump = str(configs.get("ultimo_mes_pago") or "").strip()
    if not atual_ump or competencia >= atual_ump:
        configs["ultimo_mes_pago"] = competencia
    data_cob = configs.get("data_cobranca") or configs.get("dataCobranca")
    if data_cob:
        configs["data_cobranca"] = _avancar_data_cobranca_se_passada(str(data_cob))
    if pagamento_id:
        configs["mercado_pago_payment_id"] = str(pagamento_id)
        configs["mercado_pago_pago_em"] = (
            pago_em or _sp_now().isoformat()
        )

    _supabase_rest(
        base, cabecalhos,
        "/rest/v1/empresas?id=eq."
        + urllib.parse.quote(str(empresa.get("id") or ""), safe=""),
        metodo="PATCH",
        payload={
            "configuracoes": configs,
            "updated_at": datetime.now(timezone.utc).isoformat(),
        },
        prefer="return=minimal",
    )
    return configs


def _conferir_pagamentos_pix() -> dict:
    """Consulta o Mercado Pago e libera sozinho quem pagou o Pix.

    Roda pelo botao do portal e por um laco em segundo plano, para a licenca
    (e a mensalidade) serem renovadas sem ninguem abrir o app.
    """
    import re
    import urllib.parse

    token = _mp_token()
    inicio = _sp_now()
    with _PIX_LOCK:
        _PIX_ESTADO["rodando"] = True
        _PIX_ESTADO["token_configurado"] = bool(token)

    resultado = {
        "sucesso": False,
        "token_configurado": bool(token),
        "confirmados": [],
        "ignorados": 0,
        "erros": [],
        "conferido_em": inicio.isoformat(),
    }
    try:
        if not token:
            raise RuntimeError(
                "Configure MERCADO_PAGO_ACCESS_TOKEN no .env do portal para "
                "liberar o Pix automaticamente."
            )

        from datetime import timedelta, timezone

        fim = inicio.astimezone(timezone.utc)
        comeco = fim - timedelta(days=60)
        formato = "%Y-%m-%dT%H:%M:%S.000Z"
        consulta = (
            "/v1/payments/search?sort=date_created&criteria=desc"
            "&range=date_created&begin_date=" + urllib.parse.quote(comeco.strftime(formato))
            + "&end_date=" + urllib.parse.quote(fim.strftime(formato))
            + "&limit=100"
        )
        dados = _mp_get(consulta, token)
        pagamentos = dados.get("results") or []

        base, cabecalhos = _supabase_admin_cfg()
        conhecidos = {}
        for pagamento in pagamentos:
            if str(pagamento.get("status") or "").lower() != "approved":
                resultado["ignorados"] += 1
                continue
            achado = re.match(
                r"^exodo:([^:]+):(\d{4}-(?:0[1-9]|1[0-2]))$",
                str(pagamento.get("external_reference") or ""),
            )
            if not achado:
                resultado["ignorados"] += 1
                continue
            empresa_id, competencia = achado.group(1), achado.group(2)

            if empresa_id not in conhecidos:
                linhas = _supabase_rest(
                    base, cabecalhos,
                    "/rest/v1/empresas?select=id,razao_social,configuracoes&id=eq."
                    + urllib.parse.quote(empresa_id, safe=""),
                ) or []
                conhecidos[empresa_id] = linhas[0] if linhas else None
            empresa = conhecidos[empresa_id]
            if not empresa:
                resultado["erros"].append(
                    "Pagamento %s: empresa %s nao encontrada."
                    % (pagamento.get("id"), empresa_id)
                )
                continue

            configs = _parse_configuracoes(empresa.get("configuracoes"))
            if str(configs.get("ultimo_mes_pago") or "") >= competencia:
                continue

            valor_pago = _parse_float_positivo(pagamento.get("transaction_amount"))
            esperado = _parse_float_positivo(
                configs.get("valor_mensalidade") or configs.get("valorMensalidade")
            )
            if esperado is not None and valor_pago is not None and abs(esperado - valor_pago) > 0.01:
                resultado["erros"].append(
                    "Pagamento %s (%s): valor R$ %s diferente da mensalidade R$ %s."
                    % (pagamento.get("id"), empresa.get("razao_social"),
                       valor_pago, esperado)
                )
                continue

            pago_em = str(pagamento.get("date_approved") or "") or None
            novas_configs = _aplicar_pagamento_confirmado(
                base, cabecalhos, empresa,
                competencia=competencia,
                valor=valor_pago,
                origem="mercado_pago",
                pagamento_id=str(pagamento.get("id") or ""),
                pago_em=pago_em,
            )
            # Mantem o cache da rodada em dia: dois Pix da mesma empresa nao
            # podem sobrescrever o historico um do outro.
            conhecidos[empresa_id] = dict(empresa, configuracoes=novas_configs)
            renovadas = _renovar_licencas_empresa(
                base, cabecalhos, empresa_id=empresa_id, dias=30
            )
            resultado["confirmados"].append({
                "empresa_id": empresa_id,
                "razao_social": empresa.get("razao_social") or "",
                "competencia": competencia,
                "valor": valor_pago,
                "pagamento_id": str(pagamento.get("id") or ""),
                "licencas_renovadas": renovadas,
            })
        resultado["sucesso"] = True
    except Exception as e:
        resultado["erro"] = str(e)
    finally:
        with _PIX_LOCK:
            _PIX_ESTADO["rodando"] = False
            _PIX_ESTADO["ultima_conferencia"] = resultado.get("conferido_em")
            _PIX_ESTADO["ultimo_resultado"] = resultado
    return resultado


def _log_portal(mensagem: str) -> None:
    from datetime import datetime

    caminho = ServidorPortal.log_path if "ServidorPortal" in globals() else None
    if not caminho:
        return
    try:
        with open(caminho, "a", encoding="utf-8") as arq:
            arq.write("%s %s\n" % (datetime.now().strftime("%Y-%m-%d %H:%M:%S"), mensagem))
    except OSError:
        pass


def _iniciar_conciliacao_pix(intervalo_segundos: int = 120) -> None:
    """Laco que confirma o Pix sozinho enquanto o portal estiver aberto."""

    def _laco() -> None:
        # pequena espera para o servidor terminar de subir
        time.sleep(10)
        while True:
            try:
                if _mp_token():
                    res = _conferir_pagamentos_pix()
                    if res.get("confirmados"):
                        _log_portal(
                            "[PIX] %d pagamento(s) confirmado(s) automaticamente: %s"
                            % (
                                len(res["confirmados"]),
                                ", ".join(
                                    c.get("razao_social") or c.get("empresa_id")
                                    for c in res["confirmados"]
                                ),
                            )
                        )
                    elif res.get("erro"):
                        _log_portal("[PIX] %s" % res.get("erro"))
            except Exception as erro:  # nunca derrubar o laco
                _log_portal("[PIX] falha na conciliacao: %s" % erro)
            time.sleep(max(30, int(intervalo_segundos)))

    threading.Thread(target=_laco, name="conciliacao-pix", daemon=True).start()


class ServidorPortal(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    # No Windows, SO_REUSEADDR deixa DUAS instancias escutarem a mesma porta e
    # as requisicoes passam a cair em qualquer uma delas. Desligado de
    # proposito: a segunda instancia falha ao subir (a primeira continua).
    allow_reuse_address = False

    # Preenchidos em main() apos resolver os argumentos.
    raiz: Path = Path("build/web")
    api_host: str = "127.0.0.1"
    api_port: int = 8001
    log_path: Path | None = None

    # ------------------------------------------------------------------ log
    def log_message(self, fmt: str, *args) -> None:
        linha = "[%s] %s - %s\n" % (
            time.strftime("%Y-%m-%d %H:%M:%S"),
            self.address_string(),
            fmt % args,
        )
        # Sob `pythonw` (logon sem janela) sys.stdout e None: escrever nele
        # derrubava a requisicao com "Empty reply from server".
        try:
            if sys.stdout is not None:
                sys.stdout.write(linha)
                sys.stdout.flush()
        except (AttributeError, OSError):
            pass
        if self.log_path is not None:
            try:
                with self.log_path.open("a", encoding="utf-8") as f:
                    f.write(linha)
            except OSError:
                pass

    # -------------------------------------------------------------- roteador
    def _e_api(self, caminho: str) -> bool:
        return any(
            caminho == p or caminho.startswith(p + "/") for p in PREFIXOS_API
        )

    def _e_admin(self, caminho: str) -> bool:
        # `/central-nuvem` e o endereco que a tela "Central da Nuvem" do app
        # carrega; `/central-servidor` e o nome historico do mesmo painel.
        # `/licencas` e `/pagamentos` abrem a pagina exclusiva de licencas/pagamentos.
        return caminho == "/central-servidor" or caminho.startswith("/central-servidor/") or \
               caminho == "/central-nuvem" or caminho.startswith("/central-nuvem/") or \
               caminho in ("/licencas", "/pagamentos") or \
               caminho.startswith("/licencas/") or caminho.startswith("/pagamentos/") or \
               caminho == "/admin" or caminho.startswith("/admin/")

    def _responder(self, metodo: str, com_corpo: bool) -> None:
        partes = urlsplit(self.path)
        caminho = partes.path or "/"
        try:
            if self._e_api(caminho):
                self._proxy(metodo, com_corpo)
            elif self._e_admin(caminho):
                self._admin(metodo, caminho, com_corpo)
            elif metodo in ("GET", "HEAD"):
                self._estatico(caminho, com_corpo)
            else:
                self._erro(405, "Metodo nao permitido")
        except (BrokenPipeError, ConnectionResetError):
            pass
        except Exception as e:  # nunca derrubar o servidor por uma requisicao
            self.log_message("ERRO %s %s: %s", metodo, self.path, e)
            try:
                self._erro(502, "Falha interna no portal: %s" % e)
            except Exception:
                pass

    def do_GET(self) -> None:  # noqa: N802
        self._responder("GET", True)

    def do_HEAD(self) -> None:  # noqa: N802
        self._responder("HEAD", False)

    def do_OPTIONS(self) -> None:  # noqa: N802
        self._responder("OPTIONS", True)

    def do_POST(self) -> None:  # noqa: N802
        self._responder("POST", True)

    def do_PUT(self) -> None:  # noqa: N802
        self._responder("PUT", True)

    def do_PATCH(self) -> None:  # noqa: N802
        self._responder("PATCH", True)

    def do_DELETE(self) -> None:  # noqa: N802
        self._responder("DELETE", True)

    # ---------------------------------------------------------------- proxy
    def _corpo_da_requisicao(self) -> bytes:
        tamanho = self.headers.get("Content-Length")
        if not tamanho:
            return b""
        try:
            return self.rfile.read(int(tamanho))
        except (ValueError, OSError):
            return b""

    def _aceita_gzip(self) -> bool:
        """O cliente aceita gzip? Navegador sempre manda; ferramentas nem sempre."""
        aceita = self.headers.get("Accept-Encoding", "")
        for item in aceita.split(","):
            codigo = item.split(";")[0].strip().lower()
            if codigo in ("gzip", "*"):
                return True
        return False

    def _proxy(self, metodo: str, com_corpo: bool) -> None:
        corpo = self._corpo_da_requisicao()
        cabecalhos = {}
        for chave, valor in self.headers.items():
            if chave.lower() in HOP_BY_HOP:
                continue
            cabecalhos[chave] = valor
        # O Kong fala com o PostgREST local: o Host do Funnel nao serve la.
        cabecalhos["Host"] = "%s:%d" % (self.api_host, self.api_port)

        caminho_api = urlsplit(self.path).path
        if any(
            caminho_api == p or caminho_api.startswith(p + "/")
            for p in PREFIXOS_API
        ):
            if not any(k.lower() == "apikey" for k in cabecalhos):
                chave = _chave_api_publica()
                if chave:
                    cabecalhos["apikey"] = chave
                    if not any(k.lower() == "authorization" for k in cabecalhos):
                        cabecalhos["Authorization"] = "Bearer " + chave

        conexao = http.client.HTTPConnection(
            self.api_host, self.api_port, timeout=120
        )
        try:
            conexao.request(metodo, self.path, body=corpo, headers=cabecalhos)
            resposta = conexao.getresponse()
            dados = resposta.read()
            # A carga inicial baixa ~30 tabelas de uma vez e o Kong local nao
            # comprime; sem gzip isso segurava o primeiro desenho da tela.
            dados, comprimido = _comprimir_se_vale_a_pena(
                dados,
                resposta.getheader("Content-Type") or "",
                self._aceita_gzip(),
                resposta.getheader("Content-Encoding"),
            )
            self.send_response(resposta.status, resposta.reason)
            for chave, valor in resposta.getheaders():
                if chave.lower() in HOP_BY_HOP or chave.lower() == "content-length":
                    continue
                if comprimido and chave.lower() == "content-encoding":
                    continue
                self.send_header(chave, valor)
            if comprimido:
                self.send_header("Content-Encoding", "gzip")
                self.send_header("Vary", "Accept-Encoding")
            self.send_header("Content-Length", str(len(dados)))
            self.end_headers()
            if com_corpo:
                self.wfile.write(dados)
        finally:
            conexao.close()

    # ---------------------------------------------------------------- admin
    def _admin(self, metodo: str, caminho: str, com_corpo: bool) -> None:
        """Admin panel routes: /central-servidor/ (UI), /licencas/ (UI) and /admin/ (API)."""
        # Normalize path
        if caminho in ("/central-servidor", "/central-nuvem", "/licencas", "/pagamentos"):
            caminho = caminho + "/"
        if caminho == "/admin":
            caminho = "/admin/"

        # Serve dedicated Licenses & Payments UI
        if (
            caminho.startswith("/licencas/")
            or caminho.startswith("/pagamentos/")
            or caminho.startswith("/central-servidor/licencas")
            or caminho.startswith("/central-servidor/pagamentos")
        ):
            if metodo not in ("GET", "HEAD"):
                self._erro(405, "Metodo nao permitido")
                return
            licencas_html = Path(__file__).resolve().parent / "licencas_panel.html"
            if not licencas_html.is_file():
                self._erro(404, "Pagina de licencas nao encontrada (scripts/licencas_panel.html)")
                return
            self._servir_arquivo_admin(licencas_html, com_corpo)
            return

        # Serve admin UI
        if caminho.startswith("/central-servidor/") or caminho.startswith("/central-nuvem/"):
            if metodo not in ("GET", "HEAD"):
                self._erro(405, "Metodo nao permitido")
                return
            # Serve the admin panel HTML
            admin_html = Path(__file__).resolve().parent / "admin_panel.html"
            if not admin_html.is_file():
                # Fallback inline
                fallback_html = """<!DOCTYPE html><html><head><meta charset="utf-8"><title>Central da Nuvem</title>
<style>body{font-family:sans-serif;background:#0f172a;color:#e2e8f0;padding:2rem;max-width:800px;margin:0 auto}
.card{background:#1e293b;border:1px solid #334155;border-radius:12px;padding:1.5rem;margin:1rem 0}
.btn{background:#3b82f6;color:#fff;border:none;padding:0.75rem 1.5rem;border-radius:8px;cursor:pointer;font-size:1rem}
.btn:hover{background:#2563eb}input,textarea{background:#0f172a;border:1px solid #334155;color:#e2e8f0;padding:0.5rem;border-radius:6px;width:100%;margin:0.5rem 0}
pre{background:#0f172a;border:1px solid #334155;padding:1rem;overflow:auto;max-height:400px}</style>
</head><body>
<h1>Central da Nuvem</h1>
<div class="card"><h3>Admin panel nao encontrado</h3>
<p>Copie <code>scripts/admin_panel.html</code> para <code>build/web/central-servidor/index.html</code> ou reinicie o portal.</p>
<button class="btn" onclick="location.reload()">Recarregar</button>
</div></body></html>"""
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Cache-Control", "no-cache")
                self.end_headers()
                if com_corpo:
                    self.wfile.write(fallback_html.encode("utf-8"))
                return
            self._servir_arquivo_admin(admin_html, com_corpo)
            return

        # Admin API endpoints
        if caminho.startswith("/admin/"):
            api_path = caminho[6:]  # remove "/admin"
            self._admin_api(metodo, api_path, com_corpo)
            return

        self._erro(404, "Nao encontrado")

    def _servir_arquivo_admin(self, arquivo: Path, com_corpo: bool) -> None:
        """Serve admin panel HTML with no-cache."""
        try:
            dados = arquivo.read_bytes()
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Cache-Control", "no-cache, no-store, must-revalidate")
            self.send_header("Content-Length", str(len(dados)))
            self.end_headers()
            if com_corpo:
                self.wfile.write(dados)
        except OSError:
            self._erro(404, "Admin panel nao encontrado")

    def _admin_api(self, metodo: str, caminho: str, com_corpo: bool) -> None:
        """Admin API: /admin/repair, /admin/logs, /admin/exec-sql, etc."""
        import json
        import subprocess
        import sys
        from datetime import datetime, timezone

        global _publicacao_processo, _componente_processo, _backup_processo

        # Normalize path for matching
        api_path = caminho.lstrip("/")

        if api_path == "repair" and metodo == "POST":
            try:
                body = self._corpo_da_requisicao()
                params = json.loads(body.decode("utf-8")) if body else {}
                listas = params.get("listas", ["perfis_tributarios"])
                aplicar = params.get("aplicar", False)

                raiz = Path(__file__).resolve().parent.parent
                scripts_por_lista = {
                    "perfis_tributarios": raiz / "tool" / "reparar_perfis_cloud.py",
                    "perfis_preco": raiz / "tool" / "check_other_lists.py",
                    "departamentos": raiz / "tool" / "check_other_lists.py",
                    "estoques": raiz / "tool" / "check_other_lists.py",
                }

                saidas = []
                sucesso_total = True
                executados = set()
                for lista in listas:
                    script = scripts_por_lista.get(lista)
                    if not script or not script.is_file():
                        saidas.append({"lista": lista, "sucesso": False, "erro": "script nao encontrado: %s" % script})
                        sucesso_total = False
                        continue
                    chave = str(script)
                    if chave in executados:
                        continue
                    executados.add(chave)
                    cmd = [sys.executable, str(script)]
                    if aplicar:
                        cmd.append("--aplicar")
                    result = subprocess.run(cmd, capture_output=True, text=True, timeout=120, cwd=str(raiz))
                    ok = result.returncode == 0
                    sucesso_total = sucesso_total and ok
                    saidas.append({
                        "lista": lista,
                        "script": script.name,
                        "sucesso": ok,
                        "stdout": result.stdout,
                        "stderr": result.stderr,
                    })

                response = {
                    "sucesso": sucesso_total,
                    "aplicar": aplicar,
                    "resultados": saidas,
                    "timestamp": datetime.now(timezone.utc).isoformat()
                }
            except Exception as e:
                response = {"sucesso": False, "erro": str(e), "timestamp": datetime.now(timezone.utc).isoformat()}

            self._json_response(response)
            return

        if api_path == "logs" and metodo == "GET":
            # `?linhas=N` (padrao 200, limite 50000). Le so o FIM do arquivo:
            # o log passa de 600 MB e um readlines() inteiro segurava tudo na
            # memoria. Cada linha traz o level pelo codigo HTTP: >=500 erro,
            # >=400 aviso, o resto e acesso normal.
            try:
                import re as _re
                from urllib.parse import parse_qs as _parse_qs
                from urllib.parse import urlsplit as _urlsplit

                try:
                    pedido = int(_parse_qs(_urlsplit(self.path).query).get("linhas", ["200"])[0])
                except (TypeError, ValueError):
                    pedido = 200
                quantas = max(1, min(pedido, 50000))
                linhas = _ler_fim_do_log(self.log_path, quantas)

                response = []
                for linha in linhas:
                    achado = _re.search(r'"\s+(\d{3})\s', linha)
                    codigo = int(achado.group(1)) if achado else 0
                    if codigo >= 500:
                        nivel = "error"
                    elif codigo >= 400:
                        nivel = "warning"
                    else:
                        nivel = "info"
                    response.append({
                        "time": linha.split("]")[0] + "]" if "]" in linha else "",
                        "msg": linha.split("]", 1)[1].strip() if "]" in linha else linha.strip(),
                        "level": nivel,
                        "status": codigo,
                    })
            except Exception as e:
                response = [{"time": datetime.now().isoformat(), "msg": "Erro ao ler logs: " + str(e), "level": "error", "status": 0}]
            self._json_response(response)
            return

        if api_path == "publicar" and metodo == "POST":
            # Dispara `publicar_tudo.py` em segundo plano (compila Windows, sobe
            # o pacote, grava a bridge_config e recompila o site). O painel
            # acompanha por /admin/publicar/status.
            try:
                import os as _os
                body = self._corpo_da_requisicao()
                params = json.loads(body.decode("utf-8")) if body else {}

                if _publicacao_processo is not None and _publicacao_processo.poll() is None:
                    self._json_response({
                        "iniciado": False,
                        "erro": "ja existe uma publicacao em andamento",
                        "pid": _publicacao_processo.pid,
                    })
                    return

                raiz = Path(__file__).resolve().parent.parent
                comando = [sys.executable, "publicar_tudo.py",
                           (params.get("destino") or "global").strip()]
                versao = (params.get("versao") or "").strip()
                if versao:
                    comando.append(versao)
                if params.get("force"):
                    comando.append("--force")
                if (params.get("notas") or "").strip():
                    comando += ["--notas", str(params.get("notas"))]
                if params.get("sem_build_windows"):
                    comando.append("--sem-build-windows")
                if params.get("sem_build_web"):
                    comando.append("--sem-build-web")
                if params.get("simular"):
                    comando.append("--simular")

                destino_log = raiz / "logs" / "publicar_tudo.log"
                destino_log.parent.mkdir(exist_ok=True)
                arquivo = open(destino_log, "a", encoding="utf-8", errors="replace")
                arquivo.write("\n\n===== PUBLICACAO %s =====\n"
                              % datetime.now().strftime("%d/%m/%Y %H:%M:%S"))
                arquivo.flush()

                ambiente = dict(_os.environ)
                ambiente["PYTHONIOENCODING"] = "utf-8"
                ambiente["PYTHONUNBUFFERED"] = "1"
                _publicacao_processo = subprocess.Popen(
                    comando,
                    cwd=str(raiz),
                    stdout=arquivo,
                    stderr=subprocess.STDOUT,
                    env=ambiente,
                )
                self._json_response({
                    "iniciado": True,
                    "pid": _publicacao_processo.pid,
                    "log": str(destino_log),
                    "comando": comando,
                })
            except Exception as e:
                self._json_response({"iniciado": False, "erro": str(e)})
            return

        if api_path == "publicar/status" and metodo == "GET":
            rodando = (_publicacao_processo is not None
                       and _publicacao_processo.poll() is None)
            raiz = Path(__file__).resolve().parent.parent
            linhas = _ler_fim_do_log(raiz / "logs" / "publicar_tudo.log", 300)
            self._json_response({
                "rodando": rodando,
                "pid": getattr(_publicacao_processo, "pid", None),
                "codigo_saida": None if rodando or _publicacao_processo is None
                                else _publicacao_processo.returncode,
                "linhas": linhas,
            })
            return

        if api_path == "pacotes" and metodo == "GET":
            # Lista os pacotes .zip do bucket `atualizacoes`, para o painel
            # pre-preencher a versao em vez de digitar a mao. Precisa da chave
            # de servico: a anonima tem leitura do objeto publico, mas nao
            # permissao de LISTAR o bucket.
            try:
                import re
                import urllib.request

                env = _ler_env_local()
                chave = (env.get("SUPABASE_SERVICE_ROLE_KEY")
                         or env.get("SUPABASE_ANON_KEY") or "").strip()
                base = _base_supabase(env)
                corpo = json.dumps({
                    "prefix": "", "limit": 500, "offset": 0,
                    "sortBy": {"column": "name", "order": "asc"},
                }).encode("utf-8")
                req = urllib.request.Request(
                    base + "/storage/v1/object/list/atualizacoes",
                    data=corpo,
                    method="POST",
                    headers={
                        "apikey": chave,
                        "Authorization": "Bearer " + chave,
                        "Content-Type": "application/json",
                    },
                )
                with urllib.request.urlopen(req, timeout=15) as resp:
                    itens = json.loads(resp.read().decode("utf-8", "replace"))
                versoes = []
                for item in itens or []:
                    achado = re.match(
                        r"^sistema_exodo_novo_(\d[\w.\-]*)\.zip$",
                        str(item.get("name") or ""),
                    )
                    if not achado:
                        continue
                    versoes.append({
                        "versao": achado.group(1),
                        "bytes": (item.get("metadata") or {}).get("size"),
                        "atualizado_em": item.get("updated_at"),
                    })
                versoes.sort(key=lambda v: [
                    int(parte) if parte.isdigit() else 0
                    for parte in v["versao"].split(".")
                ])
                response = {"sucesso": True, "versoes": versoes}
            except Exception as e:
                response = {"sucesso": False, "erro": str(e), "versoes": []}
            self._json_response(response)
            return

        if api_path == "backups" and metodo == "GET":
            # Backups que JA SUBIRAM para o Storage da nuvem (por empresa e o
            # banco completo), para a Central mostrar o que esta em dia e o que
            # parou de subir — sem depender de abrir o app de cada loja.
            try:
                self._json_response(_resumo_backups_nuvem())
            except Exception as e:
                self._json_response({
                    "sucesso": False,
                    "erro": str(e),
                    "empresas": [],
                    "backups_completos": [],
                    "totais": {},
                })
            return

        if api_path == "componentes" and metodo == "GET":
            # Estado dos tres canais: app (`app_latest`, pacote .zip), sinc
            # (`sync_latest`, .zip da pasta) e bridge (`latest`, .exe). Cada um
            # tem versao publicada independente.
            try:
                import re
                import urllib.request

                env = _ler_env_local()
                chave = (env.get("SUPABASE_SERVICE_ROLE_KEY")
                         or env.get("SUPABASE_ANON_KEY") or "").strip()
                base = _base_supabase(env)
                alvo = (base + "/rest/v1/bridge_config?select=id,version,download_url,updated_at"
                        "&or=(id.eq.app_latest,id.eq.latest,id.eq.sync_latest)")
                req = urllib.request.Request(
                    alvo, headers={"apikey": chave, "Authorization": "Bearer " + chave})
                with urllib.request.urlopen(req, timeout=15) as resp:
                    linhas = json.loads(resp.read().decode("utf-8", "replace"))
                publicados = {linha.get("id"): linha for linha in linhas or []}
                raiz = Path(__file__).resolve().parent.parent

                def versao_do_codigo(relativo, padrao):
                    try:
                        texto = (raiz / relativo).read_text(
                            encoding="utf-8", errors="replace")
                        achado = re.search(padrao, texto, re.M)
                        return achado.group(1) if achado else ""
                    except Exception:
                        return ""

                def exe_local(*relativos):
                    for relativo in relativos:
                        arquivo = raiz / relativo
                        if arquivo.is_file():
                            info = arquivo.stat()
                            return {
                                "arquivo": str(relativo),
                                "bytes": info.st_size,
                                "modificado": datetime.fromtimestamp(
                                    info.st_mtime, timezone.utc).isoformat(),
                            }
                    return None

                componentes = [
                    {
                        "chave": "app",
                        "rotulo": "Sistema (app)",
                        "canal": "app_latest",
                        "publicado": publicados.get("app_latest"),
                        "versao_codigo": versao_do_codigo(
                            "lib/services/app_update_service.dart",
                            r'currentAppVersion\s*=\s*"([^"]+)"'),
                        "exe": exe_local(
                            "build/windows/x64/runner/Release/sistema_exodo_novo.exe"),
                        "separado": False,
                    },
                    {
                        "chave": "sinc",
                        "rotulo": "Sincronizador",
                        "canal": "sync_latest",
                        "publicado": publicados.get("sync_latest"),
                        "versao_codigo": versao_do_codigo(
                            "sincronizar_local_supabase.py",
                            r'^VERSION\s*=\s*"([^"]+)"'),
                        "exe": exe_local("SincronizadorNuvem.exe"),
                        "separado": True,
                    },
                    {
                        "chave": "bridge",
                        "rotulo": "Bridge NFC-e",
                        "canal": "latest",
                        "publicado": publicados.get("latest"),
                        "versao_codigo": versao_do_codigo(
                            "backend_nfce/main.py",
                            r'^BRIDGE_VERSION\s*=\s*"([^"]+)"'),
                        "exe": exe_local("ExodoNfceBridge.exe"),
                        "separado": True,
                    },
                ]
                response = {"sucesso": True, "componentes": componentes}
            except Exception as e:
                response = {"sucesso": False, "erro": str(e), "componentes": []}
            self._json_response(response)
            return

        if api_path == "publicar-componente" and metodo == "POST":
            # Publica sinc ou bridge sozinho (sem recompilar o app nem o site).
            # `import os as _os`: a função já tem um `import os` local noutro
            # trecho, então usar `os` aqui daria UnboundLocalError.
            import os as _os
            try:
                body = self._corpo_da_requisicao()
                params = json.loads(body.decode("utf-8")) if body else {}
                componente = (params.get("componente") or "").strip().lower()
                if componente not in ("sinc", "bridge"):
                    self._json_response({
                        "iniciado": False,
                        "erro": "componente invalido (use sinc ou bridge)",
                    })
                    return
                if (_componente_processo is not None
                        and _componente_processo.poll() is None):
                    self._json_response({
                        "iniciado": False,
                        "erro": "ja existe uma publicacao de componente em andamento",
                        "pid": _componente_processo.pid,
                    })
                    return

                raiz = Path(__file__).resolve().parent.parent
                comando = [sys.executable, "publicar_componente.py", componente]
                versao = (params.get("versao") or "").strip()
                if versao:
                    comando.append(versao)
                if params.get("build"):
                    comando.append("--build")
                if params.get("simular"):
                    comando.append("--simular")

                destino_log = raiz / "logs" / "publicar_componente.log"
                destino_log.parent.mkdir(exist_ok=True)
                arquivo = open(destino_log, "a", encoding="utf-8", errors="replace")
                arquivo.write("\n\n===== COMPONENTE %s =====\n"
                              % datetime.now().strftime("%d/%m/%Y %H:%M:%S"))
                arquivo.flush()

                ambiente = dict(_os.environ)
                ambiente["PYTHONIOENCODING"] = "utf-8"
                ambiente["PYTHONUNBUFFERED"] = "1"
                _componente_processo = subprocess.Popen(
                    comando, cwd=str(raiz), stdout=arquivo,
                    stderr=subprocess.STDOUT, env=ambiente,
                )
                self._json_response({
                    "iniciado": True,
                    "pid": _componente_processo.pid,
                    "log": str(destino_log),
                })
            except Exception as e:
                self._json_response({"iniciado": False, "erro": str(e)})
            return

        if api_path == "componente/status" and metodo == "GET":
            rodando = (_componente_processo is not None
                       and _componente_processo.poll() is None)
            raiz = Path(__file__).resolve().parent.parent
            linhas = _ler_fim_do_log(raiz / "logs" / "publicar_componente.log", 120)
            self._json_response({
                "rodando": rodando,
                "pid": getattr(_componente_processo, "pid", None),
                "codigo_saida": None if rodando or _componente_processo is None
                                else _componente_processo.returncode,
                "linhas": linhas,
            })
            return

        if api_path == "maquinas" and metodo == "GET":
            # Quem está online (bridge_status), qual versão de sinc roda em cada
            # PC e quantos conflitos esperam decisão — é por aqui que se vê uma
            # máquina da LAN que parou de sincronizar.
            try:
                import urllib.request

                env = _ler_env_local()
                chave = (env.get("SUPABASE_SERVICE_ROLE_KEY")
                         or env.get("SUPABASE_ANON_KEY") or "").strip()
                base = _base_supabase(env)

                def buscar(caminho, contagem=False):
                    cabecalhos = {"apikey": chave,
                                  "Authorization": "Bearer " + chave}
                    if contagem:
                        cabecalhos["Prefer"] = "count=exact"
                    req = urllib.request.Request(base + caminho,
                                                 headers=cabecalhos)
                    with urllib.request.urlopen(req, timeout=20) as resp:
                        dados = json.loads(resp.read().decode("utf-8", "replace"))
                        faixa = resp.headers.get("Content-Range") or ""
                    return dados, faixa

                maquinas, _ = buscar(
                    "/rest/v1/bridge_status?select=id,pc_name,online,versao_software,"
                    "versao_windows,ultima_atualizacao&order=ultima_atualizacao.desc")

                # O PostgREST limita a resposta (1000 linhas por padrão): o
                # total de verdade vem do `count=exact` no Content-Range, e a
                # quebra por tabela é feita na amostra mais recente.
                def total(caminho):
                    _, faixa = buscar(caminho, contagem=True)
                    try:
                        return int(faixa.rsplit("/", 1)[-1])
                    except (ValueError, IndexError):
                        return None

                pendentes_total = total(
                    "/rest/v1/exodo_sync_conflitos?select=id&resolvido=eq.false&limit=1")
                total_geral = total("/rest/v1/exodo_sync_conflitos?select=id&limit=1")
                amostra, _ = buscar(
                    "/rest/v1/exodo_sync_conflitos?select=tabela,resolvido&limit=300")

                por_tabela = {}
                for linha in amostra or []:
                    tabela = str(linha.get("tabela") or "?")
                    item = por_tabela.setdefault(tabela, {"tabela": tabela,
                                                          "pendentes": 0, "total": 0})
                    item["total"] += 1
                    if linha.get("resolvido") is False:
                        item["pendentes"] += 1
                resumo = sorted(por_tabela.values(),
                                key=lambda i: -i["pendentes"])
                response = {
                    "sucesso": True,
                    "maquinas": maquinas or [],
                    "conflitos": {
                        "pendentes": pendentes_total,
                        "total": total_geral,
                        "amostra": len(amostra or []),
                        "por_tabela": resumo[:25],
                    },
                }
            except Exception as e:
                response = {"sucesso": False, "erro": str(e),
                            "maquinas": [], "conflitos": {}}
            self._json_response(response)
            return

        if api_path == "exec-sql" and metodo == "POST":
            # This would need a PostgREST function to execute arbitrary SQL
            # For now return guidance
            response = {"sucesso": False, "msg": "Use PostgREST REST API ou crie uma function RPC no Postgres para SQL arbitrário", "timestamp": datetime.now(timezone.utc).isoformat()}
            self._json_response(response)
            return

        if api_path == "debug" and metodo == "GET":
            # Return debug info via proxy to Supabase
            self._proxy("GET", True)  # Will be handled by normal proxy
            return

        # --- Novo: Disparar workflow GitHub Actions ---
        if api_path == "github/dispatch" and metodo == "POST":
            try:
                body = self._corpo_da_requisicao()
                params = json.loads(body.decode("utf-8")) if body else {}
                workflow = params.get("workflow", "flutter_web")
                ref = params.get("ref", "main")
                # Se tiver secret GITHUB_TOKEN no .env, usa ele; senão usa anon key
                env = _ler_env_local()
                github_token = env.get("GITHUB_TOKEN", "")
                headers = {
                    "Accept": "application/vnd.github+json",
                }
                if github_token:
                    headers["Authorization"] = f"Bearer {github_token}"
                else:
                    # Fallback: usa anon key (funciona para repositorios publicos ou com permissao)
                    chave = env.get("SUPABASE_ANON_KEY") or ""
                    if chave:
                        headers["X-GitHub-Api-Version"] = "2022-11-28"
                
                import urllib.request
                base = "https://api.github.com"
                repo = env.get("GITHUB_REPOSITORY", "")
                url = f"{base}/repos/{repo}/dispatches" if repo else ""
                
                payload = json.dumps({
                    "event_type": workflow,
                    "client_payload": {"ref": ref}
                }).encode() if url else b""
                
                req = urllib.request.Request(
                    url,
                    data=payload,
                    headers={**headers, "Content-Type": "application/json"},
                    method="POST"
                )
                with urllib.request.urlopen(req, timeout=30) as r:
                    resposta = r.read().decode("utf-8")
                    self._json_response({
                        "status": "queued",
                        "message": "Workflow disparado na nuvem GitHub",
                        "raw": resposta[:200]
                    })
            except Exception as e:
                self._json_response({"erro": str(e)}, 500)
            return

        # ============================================================
        # BANCO DE DADOS (local do servidor OU de um cliente)
        # ============================================================
        if api_path == "local/tables" and metodo == "GET":
            try:
                q = parse_qs(urlsplit(self.path).query)
                schema = q.get("schema", ["public"])[0]
                conn = _conn_de_query(urlsplit(self.path).query)
                tables = _get_local_tables(schema, dados=conn)
                self._json_response({
                    "schema": schema,
                    "tables": tables,
                    "origem": conn["host"] if conn else "local",
                })
            except Exception as e:
                self._json_response({"erro": str(e)}, 500)
            return

        if api_path == "local/columns" and metodo == "GET":
            try:
                q = parse_qs(urlsplit(self.path).query)
                table = q.get("table", [None])[0]
                schema = q.get("schema", ["public"])[0]
                conn = _conn_de_query(urlsplit(self.path).query)
                if not table:
                    self._json_response({"erro": "Parametro 'table' obrigatorio"}, 400)
                    return
                cols = _get_table_columns(table, schema, dados=conn)
                self._json_response({"table": table, "schema": schema, "columns": cols})
            except Exception as e:
                self._json_response({"erro": str(e)}, 500)
            return

        if api_path == "local/query" and metodo == "POST":
            sql = ""
            try:
                body = self._corpo_da_requisicao()
                params = json.loads(body.decode("utf-8")) if body else {}
                sql = (params.get("sql") or "").strip()
                limit = int(params.get("limit", 1000) or 1000)
                read_only = params.get("read_only", True)
                conn = _dados_conexao(params.get("conn"))

                if not sql:
                    self._json_response({"erro": "Campo 'sql' obrigatorio"}, 400)
                    return

                # Trava de seguranca: por padrao so SELECT.
                if read_only and not sql.lstrip().upper().startswith("SELECT"):
                    self._json_response({"erro": "Apenas SELECT permitido (desmarque 'Somente leitura' para DML/DDL)"}, 400)
                    return

                result = _execute_local_sql(
                    sql, None, fetch=read_only, limit=limit, dados=conn
                )
                if isinstance(result, list):
                    self._json_response({
                        "sql": sql, "rows": result, "count": len(result),
                        "origem": conn["host"] if conn else "local",
                    })
                else:
                    self._json_response({
                        "sql": sql, "affected_rows": result.get("affected_rows"),
                        "origem": conn["host"] if conn else "local",
                    })
            except Exception as e:
                self._json_response({"erro": str(e), "sql": sql}, 500)
            return



        # --- Migracoes de schema (fonte unica: scripts/migrations) ---
        # A pasta tool/migrations era um esquema antigo com 3 exemplos e gravava
        # em `_schema_migrations`, tabela que o app nunca le. O app aplica os
        # arquivos de scripts/migrations e registra em `public.schema_migrations`
        # (versao integer + nome) — e isso que este endpoint passa a refletir.
        if api_path == "migrations/list" and metodo == "GET":
            import re as _re
            from urllib.parse import urlsplit as _urlsplit
            try:
                conn_dados = _conn_de_query(_urlsplit(self.path).query)
                base = Path(__file__).resolve().parent.parent / "scripts" / "migrations"
                aplicadas = set()
                aviso = ""
                try:
                    conn = _get_local_pg_conn(conn_dados)
                    try:
                        with conn.cursor() as cur:
                            cur.execute("SELECT versao FROM public.schema_migrations")
                            aplicadas = {int(r[0]) for r in cur.fetchall()}
                    finally:
                        conn.close()
                except Exception as e:
                    # Banco antigo, sem a tabela de controle: nada aplicado ainda.
                    aviso = str(e)[:200]
                migrations = []
                for f in sorted(base.glob("*.sql")):
                    casou = _re.match(r"^(\d+)", f.name)
                    if not casou:
                        continue
                    versao = int(casou.group(1))
                    migrations.append({
                        "versao": versao,
                        "arquivo": f.name,
                        "aplicada": versao in aplicadas,
                    })
                self._json_response({
                    "migrations": migrations,
                    "origem": conn_dados["host"] if conn_dados else "local",
                    "total": len(migrations),
                    "pendentes": len([m for m in migrations if not m["aplicada"]]),
                    "aviso": aviso,
                })
            except Exception as e:
                self._json_response({"erro": str(e)}, 500)
            return

        if api_path == "migrations/run" and metodo == "POST":
            # Aplica migracoes no banco ESCOLHIDO no painel (conexao salva do
            # cliente ou o banco desta maquina). `todas: true` roda as pendentes
            # em ordem; `versao: N` roda uma especifica. Cada arquivo roda numa
            # transacao e e registrado em public.schema_migrations — o mesmo
            # controle que o app usa no boot, entao nao ha aplicacao dobrada.
            import json
            import re as _re
            body = self._corpo_da_requisicao()
            params = json.loads(body.decode("utf-8")) if body else {}
            versao = params.get("versao")
            todas = bool(params.get("todas"))
            forcar = bool(params.get("forcar"))
            descricao = params.get("descricao", "Aplicado via portal")
            conn_dados = _dados_conexao(params.get("conn") or params)
            base = Path(__file__).resolve().parent.parent / "scripts" / "migrations"
            arquivos = []
            for f in sorted(base.glob("*.sql")):
                casou = _re.match(r"^(\d+)", f.name)
                if casou:
                    arquivos.append((int(casou.group(1)), f))
            if not arquivos:
                self._json_response(
                    {"erro": "Nenhuma migration em scripts/migrations/"}, 404
                )
                return
            if not todas:
                if versao in (None, ""):
                    self._json_response(
                        {"erro": "Informe 'versao' ou 'todas=true'"}, 400
                    )
                    return
                try:
                    alvo = int(versao)
                except (TypeError, ValueError):
                    self._json_response({"erro": "Versao invalida: %s" % versao}, 400)
                    return
                arquivos = [a for a in arquivos if a[0] == alvo]
                if not arquivos:
                    self._json_response(
                        {"erro": "Migration %s nao encontrada" % alvo}, 404
                    )
                    return
            try:
                info = _aplicar_migracoes(conn_dados, arquivos, forcar)
                self._json_response({
                    "sucesso": info["sucesso"],
                    "origem": conn_dados["host"] if conn_dados else "local",
                    "descricao": descricao,
                    "resultados": info["resultados"],
                    "aplicadas": info["aplicadas"],
                })
            except Exception as e:
                self._json_response({"erro": str(e)}, 500)
            return

        if api_path == "migrations/run_all" and metodo == "POST":
            # Aplica as pendentes em TODAS as conexoes salvas (aba Banco Local)
            # e devolve um relatorio por cliente. A falha de um cliente nao
            # interrompe os outros: cada um tem conexao e transacao proprias.
            import json
            import time as _time
            body = self._corpo_da_requisicao()
            params = json.loads(body.decode("utf-8")) if body else {}
            forcar = bool(params.get("forcar"))
            arquivos = _arquivos_migracao()
            if not arquivos:
                self._json_response(
                    {"erro": "Nenhuma migration em scripts/migrations/"}, 404
                )
                return
            conexoes = _ler_conexoes()
            if not conexoes:
                self._json_response(
                    {"erro": "Nenhuma conexao de cliente salva na aba Banco Local"}, 400
                )
                return
            relatorio = []
            for salva in conexoes:
                nome = (salva.get("nome") or "").strip() or "(sem nome)"
                dados = _dados_conexao({"nome": nome})
                inicio = _time.time()
                item = {
                    "cliente": nome,
                    "banco": dados.get("banco") if dados else salva.get("banco"),
                    "host": dados.get("host") if dados else salva.get("host"),
                }
                try:
                    info = _aplicar_migracoes(dados, arquivos, forcar)
                    item.update({
                        "status": "ok" if info["sucesso"] else "erro",
                        "aplicadas": info["aplicadas"],
                        "puladas": info["puladas"],
                        "erro": next(
                            (r["erro"] for r in info["resultados"] if r.get("erro")),
                            None,
                        ),
                    })
                except Exception as e:
                    # Em falha de login o psycopg2 nao consegue decodificar a
                    # mensagem localizada do libpq e o texto sai como
                    # "'utf-8' codec can't decode...". Troca por algo util.
                    msg = str(e)
                    if "codec can't decode" in msg:
                        msg = "nao foi possivel conectar em %s:%s/%s" % (
                            item.get("host") or "?",
                            salva.get("porta") or "5432",
                            item.get("banco") or "?",
                        )
                    item.update({
                        "status": "erro", "aplicadas": [], "puladas": [],
                        "erro": msg[:300],
                    })
                item["duracao_ms"] = int((_time.time() - inicio) * 1000)
                relatorio.append(item)
            self._json_response({
                "sucesso": all(c["status"] == "ok" for c in relatorio),
                "total_clientes": len(relatorio),
                "clientes_ok": len([c for c in relatorio if c["status"] == "ok"]),
                "clientes_com_erro": len([c for c in relatorio if c["status"] != "ok"]),
                "migrations_total": len(arquivos),
                "relatorio": relatorio,
            })
            return

        if api_path == "local/test" and metodo == "POST":
            try:
                body = self._corpo_da_requisicao()
                params = json.loads(body.decode("utf-8")) if body else {}
                conn = _dados_conexao(params.get("conn") or params)
                linhas = _execute_local_sql(
                    "SELECT 1 AS ok, current_database() AS banco, current_user AS usuario, inet_server_addr()::text AS servidor",
                    None, fetch=True, dados=conn,
                )
                self._json_response({
                    "conectado": True,
                    "origem": conn["host"] if conn else "local",
                    "info": linhas[0] if linhas else {},
                })
            except Exception as e:
                self._json_response({"conectado": False, "erro": str(e)}, 200)
            return

        if api_path == "local/connections" and metodo == "GET":
            self._json_response({
                "conexoes": [_mascarar_conexao(c) for c in _ler_conexoes()]
            })
            return

        if api_path == "local/connections" and metodo == "POST":
            try:
                body = self._corpo_da_requisicao()
                params = json.loads(body.decode("utf-8")) if body else {}
                nome = (params.get("nome") or "").strip()
                if not nome:
                    self._json_response({"erro": "Informe um nome para a conexao"}, 400)
                    return
                dados = _dados_conexao(params) or {}
                lista = _ler_conexoes()
                # Se a senha veio mascarada/vazia e ja existe, mantem a antiga.
                antiga = next((c for c in lista if (c.get("nome") or "").lower() == nome.lower()), None)
                if antiga and (not params.get("senha") or params.get("senha") == "****"):
                    dados["senha"] = antiga.get("senha", "")
                registro = {
                    "nome": nome,
                    "host": dados.get("host"),
                    "porta": dados.get("porta"),
                    "banco": dados.get("banco"),
                    "usuario": dados.get("usuario"),
                    "senha": dados.get("senha", ""),
                }
                lista = [c for c in lista if (c.get("nome") or "").lower() != nome.lower()]
                lista.append(registro)
                lista.sort(key=lambda c: (c.get("nome") or "").lower())
                _salvar_conexoes(lista)
                self._json_response({"sucesso": True, "conexao": _mascarar_conexao(registro)})
            except Exception as e:
                self._json_response({"erro": str(e)}, 500)
            return

        if api_path == "local/connections" and metodo == "DELETE":
            try:
                q = parse_qs(urlsplit(self.path).query)
                nome = (q.get("nome", [""])[0] or "").strip()
                if not nome:
                    self._json_response({"erro": "Parametro 'nome' obrigatorio"}, 400)
                    return
                lista = [c for c in _ler_conexoes() if (c.get("nome") or "").lower() != nome.lower()]
                _salvar_conexoes(lista)
                self._json_response({"sucesso": True, "removida": nome})
            except Exception as e:
                self._json_response({"erro": str(e)}, 500)
            return

        if api_path == "local/dsn" and metodo == "GET":
            try:
                dsn = _get_local_pg_dsn()
                import re
                safe_dsn = re.sub(r':([^:@]+)@', ':****@', dsn) if dsn else None
                self._json_response({"dsn": safe_dsn, "conectado": bool(dsn)})
            except Exception as e:
                self._json_response({"erro": str(e), "conectado": False}, 500)
            return

        if api_path == "tabelas" and metodo == "GET":
            # Lista todas as tabelas do schema public da NUBEM (via OpenAPI do
            # PostgREST com a chave de servico -- a anon key nao abre o /openapi).
            texto = ""
            status_up = None
            try:
                env2 = _ler_env_local()
                chave = (
                    env2.get("SUPABASE_SERVICE_ROLE_KEY")
                    or env2.get("SUPABASE_ANON_KEY")
                    or ""
                ).strip()
                status_up, dados = _proxy_get(
                    "/rest/v1/",
                    {
                        "apikey": chave,
                        "Authorization": "Bearer " + chave,
                        "Accept": "application/json",
                        "Host": "%s:%d" % (ServidorPortal.api_host, ServidorPortal.api_port),
                    },
                )
                texto = dados.decode("utf-8")
                doc = json.loads(texto)
                nomes = []
                for rota, info in (doc.get("paths") or {}).items():
                    partes = [p for p in rota.strip("/").split("/") if p]
                    if len(partes) != 1:
                        continue
                    topo = partes[0]
                    if topo.startswith(("auth", "storage", "realtime", "functions", "graphql", "rpc", "pg", "api")):
                        continue
                    nomes.append(topo)
                self._json_response({
                    "tabelas": sorted(set(nomes)),
                    "origem": "nuvem",
                    "total": len(set(nomes)),
                })
            except Exception as e:
                self._json_response({
                    "erro": str(e),
                    "tabelas": [],
                    "origem": "nuvem",
                }, 500)
            return

        # --------------------------------------------------------------- EDITOR GENERICO DE TABELAS
        if api_path == "local/rows" and metodo == "GET":
            try:
                from urllib.parse import parse_qs as _parse_qs
                from urllib.parse import urlsplit as _urlsplit
                qq = _parse_qs(_urlsplit(self.path).query)

                def _q_(chave, padrao=""):
                    v = qq.get(chave)
                    return v[0] if v else padrao

                tabela = _q_("tabela")
                schema = _q_("schema", "public") or "public"
                if not _identificador_valido(tabela) or not _identificador_valido(schema):
                    self._json_response({"sucesso": False, "erro": "Nome de tabela invalido"}, 400)
                    return
                conn_dados = _conn_de_query(_urlsplit(self.path).query)
                colunas = _get_table_columns(tabela, schema, dados=conn_dados)
                pks = _colunas_pk(tabela, schema, dados=conn_dados)
                col_names = [c["column_name"] for c in colunas]

                try:
                    pagina = max(1, int(_q_("pagina", "1") or 1))
                except (TypeError, ValueError):
                    pagina = 1
                try:
                    por_pagina = int(_q_("por_pagina", "50") or 50)
                except (TypeError, ValueError):
                    por_pagina = 50
                por_pagina = max(1, min(por_pagina, 500))
                busca = _q_("busca", "").strip()
                ordem = _q_("ordem", "").strip()
                direcao = "DESC" if _q_("direcao", "asc").lower() == "desc" else "ASC"

                ref_sql = '"' + schema.replace('"', '""') + '"."' + tabela.replace('"', '""') + '"'
                where_sql = ""
                params_busca = []
                if busca:
                    conds = []
                    for c in col_names:
                        conds.append('CAST("' + c + '" AS text) ILIKE %s')
                        params_busca.append("%" + busca + "%")
                    where_sql = "WHERE " + " OR ".join(conds)
                total = _execute_local_sql(
                    "SELECT count(*) AS n FROM " + ref_sql + (where_sql if where_sql else ""),
                    tuple(params_busca) if params_busca else None, fetch=True, dados=conn_dados,
                )[0]["n"]

                sql_rows = "SELECT * FROM " + ref_sql + (where_sql if where_sql else "")
                if ordem and ordem in col_names:
                    sql_rows += " ORDER BY " + ordem + " " + direcao
                sql_rows += " LIMIT " + str(int(por_pagina)) + " OFFSET " + str(int((pagina - 1) * por_pagina))
                linhas = _execute_local_sql(sql_rows, tuple(params_busca) if params_busca else None, fetch=True, limit=int(por_pagina), dados=conn_dados)

                self._json_response({
                    "sucesso": True, "tabela": tabela, "schema": schema,
                    "colunas": colunas, "pks": pks, "total": int(total or 0),
                    "pagina": pagina, "por_pagina": por_pagina, "linhas": linhas,
                })
            except Exception as e:
                self._json_response({"sucesso": False, "erro": str(e)}, 500)
            return

        if api_path == "local/rows" and metodo == "POST":
            try:
                corpo = self._corpo_da_requisicao()
                body = json.loads(corpo.decode("utf-8")) if corpo else {}
                tabela = (body.get("tabela") or "").strip()
                schema = (body.get("schema") or "public").strip() or "public"
                acao = (body.get("acao") or "").strip().lower()
                valores = body.get("valores") or {}
                pk = body.get("pk") or {}
                if not _identificador_valido(tabela) or not _identificador_valido(schema):
                    self._json_response({"sucesso": False, "erro": "Nome de tabela invalido"}, 400)
                    return
                if acao not in ("insert", "update", "delete"):
                    self._json_response({"sucesso": False, "erro": "acao invalida: " + str(acao)}, 400)
                    return
                conn_dados = _dados_conexao(body)
                colunas = _get_table_columns(tabela, schema, dados=conn_dados)
                tipo_por_col = {c["column_name"]: (c.get("data_type") or "") for c in colunas}
                pks = _colunas_pk(tabela, schema, dados=conn_dados)
                ref_sql = '"' + schema.replace('"', '""') + '"."' + tabela.replace('"', '""') + '"'
                tipo_col = lambda c: tipo_por_col.get(c, "")

                if acao == "insert":
                    cols = [c for c in valores if _identificador_valido(c)]
                    if not cols:
                        self._json_response({"sucesso": False, "erro": "Nenhuma coluna valida informada"}, 400)
                        return
                    col_defs = ", ".join('"%s"' % c for c in cols)
                    placeholders = ", ".join(["%s"] * len(cols))
                    sql = "INSERT INTO " + ref_sql + " (" + col_defs + ") VALUES (" + placeholders + ")"
                    vals = tuple(_normalizar_valor(tipo_col(c), valores.get(c)) for c in cols)
                    res = _execute_local_sql(sql, vals, fetch=False, dados=conn_dados)
                    self._json_response({"sucesso": True, "acao": "insert", "afetadas": res.get("affected_rows", 0)})
                    return

                if acao == "update":
                    cols = [c for c in valores if _identificador_valido(c)]
                    if not cols:
                        self._json_response({"sucesso": False, "erro": "Nenhuma coluna valida informada"}, 400)
                        return
                    sets = ", ".join('"' + c + '" = %s' for c in cols)
                    alvos = [p for p in pks if p in (pk or {})]
                    if not alvos:
                        self._json_response({"sucesso": False, "erro": "PK da tabela nao informada para update"}, 400)
                        return
                    conds = ['"' + p + '" = %s' for p in alvos]
                    sql = "UPDATE " + ref_sql + " SET " + sets + " WHERE " + " AND ".join(conds)
                    params = [ _normalizar_valor(tipo_col(c), valores.get(c)) for c in cols ]
                    params += [ _normalizar_valor(tipo_col(p), (pk or {})[p]) for p in alvos ]
                    res = _execute_local_sql(sql, tuple(params), fetch=False, dados=conn_dados)
                    self._json_response({"sucesso": True, "acao": "update", "afetadas": res.get("affected_rows", 0)})
                    return

                # delete
                alvos = [p for p in pks if p in (pk or {})]
                if not alvos:
                    self._json_response({"sucesso": False, "erro": "PK da tabela nao informada para delete"}, 400)
                    return
                conds = ['"' + p + '" = %s' for p in alvos]
                sql = "DELETE FROM " + ref_sql + " WHERE " + " AND ".join(conds)
                params = [ _normalizar_valor(tipo_col(p), (pk or {})[p]) for p in alvos ]
                res = _execute_local_sql(sql, tuple(params), fetch=False, dados=conn_dados)
                self._json_response({"sucesso": True, "acao": "delete", "afetadas": res.get("affected_rows", 0)})
            except Exception as e:
                self._json_response({"sucesso": False, "erro": str(e)}, 500)
            return

        if api_path == "conflitos" and metodo == "GET":
            try:
                from urllib.parse import parse_qs as _parse_qs
                from urllib.parse import urlsplit as _urlsplit
                qq = _parse_qs(_urlsplit(self.path).query)
                def _q_(chave, padrao=""):
                    v = qq.get(chave)
                    return v[0] if v else padrao
                modo = _q_("resolvido", "false").lower()
                where = ""
                params = []
                if modo == "true":
                    where = "WHERE resolvido = true"
                elif modo == "todos":
                    where = "WHERE resolvido = false"
                else:
                    where = "WHERE resolvido = false"
                tabela_filtro = _q_("tabela", "").strip()
                if tabela_filtro:
                    where = (where + " AND " if where else "") + "tabela ILIKE %s"
                    params.append("%" + tabela_filtro + "%")
                ref_sql = '"public"."exodo_sync_conflitos"'
                limite = max(1, min(int(_q_("por_pagina", "50") or 50), 500))
                offset = max(0, int(_q_("pagina", "1") or 1) - 1) * limite
                linhas = _execute_local_sql(
                    "SELECT id, tabela, registro_id, dados_locais, dados_nuvem, resolvido, empresa_id, criado_em, visto_em "
                    "FROM " + ref_sql + ((" WHERE " + where[len("WHERE "):]) if where else "") + " ORDER BY criado_em DESC LIMIT " + str(limite) + " OFFSET " + str(offset),
                    tuple(params) if params else None, fetch=True, limit=limite, dados=None,
                )
                totais = {"false": 0, "true": 0}
                try:
                    agrupado = _execute_local_sql(
                        "SELECT resolvido, count(*) AS n FROM " + ref_sql + ((" WHERE " + where[len("WHERE "):]) if where else "") + " GROUP BY resolvido",
                        tuple(params) if params else None, fetch=True, dados=None,
                    )
                    for r in agrupado:
                        totais[str(r.get("resolvido"))] = int(r.get("n") or 0)
                except Exception:
                    pass
                self._json_response({"sucesso": True, "conflitos": linhas, "totais": totais, "modo": modo})
            except Exception as e:
                self._json_response({"sucesso": False, "erro": str(e)}, 500)
            return

        if api_path == "conflitos/resolver" and metodo == "POST":
            try:
                corpo = self._corpo_da_requisicao()
                body = json.loads(corpo.decode("utf-8")) if corpo else {}
                ids = body.get("ids") or []
                todos = bool(body.get("todos"))
                tabela_filtro = (body.get("tabela") or "").strip()
                ref_sql = '"public"."exodo_sync_conflitos"'
                conds = ["resolvido = false"] if todos else ["id = ANY(%s)"]
                params = [list(ids)] if (not todos and ids) else []
                if tabela_filtro:
                    conds.append("tabela = %s")
                    params.append(tabela_filtro)
                sql = "UPDATE " + ref_sql + " SET resolvido = true, visto_em = now() WHERE " + " AND ".join(conds)
                res = _execute_local_sql(sql, tuple(params) if params else None, fetch=False, dados=None)
                self._json_response({"sucesso": True, "acao": "resolver_conflitos", "afetadas": res.get("affected_rows", 0)})
            except Exception as e:
                self._json_response({"sucesso": False, "erro": str(e)}, 500)
            return

        if api_path == "sync/erros" and metodo == "GET":
            try:
                erros = _execute_local_sql(
                    "SELECT id, empresa_id, pc_name, evento, detalhes, erro, created_at FROM "
                    '"public"."sync_logs" WHERE COALESCE(erro, \'\') <> \'\' '
                    "ORDER BY created_at DESC LIMIT 100",
                    None, fetch=True, limit=100, dados=None,
                )
                status = _execute_local_sql(
                    "SELECT pc_name, empresa_id, ultima_sincronizacao, ultimo_erro, ultimo_erro_data, fila_pendente, versao_app, online FROM "
                    '"public"."sync_status" ORDER BY ultima_sincronizacao DESC NULLS LAST LIMIT 50',
                    None, fetch=True, limit=50, dados=None,
                )
                self._json_response({"sucesso": True, "erros": erros, "status": status})
            except Exception as e:
                self._json_response({"sucesso": False, "erro": str(e)}, 500)
            return

        if api_path == "servicos" and metodo == "GET":
            try:
                self._json_response(_status_servicos())
            except Exception as e:
                self._json_response({"sucesso": False, "erro": str(e)}, 500)
            return

        if api_path == "servicos" and metodo == "GET":
            try:
                self._json_response(_status_servicos())
            except Exception as e:
                self._json_response({"sucesso": False, "erro": str(e)}, 500)
            return

        if api_path == "acoes" and metodo == "GET":
            try:
                import shutil as _shutil
                from pathlib import Path as _Path
                log_atual = self.log_path
                info_log = {"caminho": str(log_atual) if log_atual else None, "bytes": 0}
                try:
                    if log_atual is not None and log_atual.is_file():
                        info_log["bytes"] = int(log_atual.stat().st_size or 0)
                except Exception:
                    pass
                info_backup = {"rodando": _backup_processo is not None and _backup_processo.poll() is None,
                               "pid": (_backup_processo.pid if _backup_processo is not None else None)}
                try:
                    import subprocess as _sp
                    r = _sp.run(["tasklist", "/FI", "IMAGENAME eq SincronizadorNuvem.exe", "/NH"], capture_output=True, text=True, timeout=8, creationflags=getattr(_sp, "CREATE_NO_WINDOW", 0))
                    rodando = "SincronizadorNuvem.exe" in (r.stdout or "")
                except Exception:
                    rodando = False
                try:
                    disco = _shutil.disk_usage("C:\\")
                    disco_info = {"livres_bytes": int(disco.free)}
                except Exception:
                    disco_info = {}
                self._json_response({
                    "sucesso": True,
                    "acoes": {
                        "backup": info_backup,
                        "sincronizador": {"rodando": rodando},
                        "cache": {"entradas": len(_cache_gzip)},
                        "log": info_log,
                        "disco": disco_info,
                    },
                })
            except Exception as e:
                self._json_response({"sucesso": False, "erro": str(e)}, 500)
            return

        if api_path == "acoes" and metodo == "POST":
            try:
                corpo = self._corpo_da_requisicao()
                body = json.loads(corpo.decode("utf-8")) if corpo else {}
                acao = (body.get("acao") or "").strip().lower()
                if acao == "backup":
                    import os as _os
                    raiz = Path(__file__).resolve().parent.parent
                    destino_log = raiz / "logs" / "backup_manual.log"
                    destino_log.parent.mkdir(exist_ok=True)
                    arquivo = open(destino_log, "a", encoding="utf-8", errors="replace")
                    arquivo.write("\n\n===== BACKUP MANUAL %s =====\n" % datetime.now().strftime("%d/%m/%Y %H:%M:%S"))
                    arquivo.flush()
                    comando = ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(raiz / "backup_nuvem_local.ps1")]
                    _backup_processo = subprocess.Popen(comando, cwd=str(raiz), stdout=arquivo, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, env=dict(_os.environ, PYTHONIOENCODING="utf-8"))
                    self._json_response({"sucesso": True, "acao": "backup", "iniciado": True, "pid": _backup_processo.pid})
                    return
                if acao == "reiniciar_sincronizador":
                    import subprocess as _sp
                    import time as _tempo
                    _sp.run(["taskkill", "/IM", "SincronizadorNuvem.exe", "/F"], capture_output=True, text=True, timeout=20, creationflags=getattr(_sp, "CREATE_NO_WINDOW", 0))
                    _tempo.sleep(3)
                    _sp.Popen([r"C:\SistemaExodo\SincronizadorNuvem.exe"], cwd=r"C:\SistemaExodo", close_fds=True, creationflags=getattr(_sp, "DETACHED_PROCESS", 0) | getattr(_sp, "CREATE_NEW_PROCESS_GROUP", 0), stdin=_sp.DEVNULL, stdout=_sp.DEVNULL, stderr=_sp.DEVNULL)
                    self._json_response({"sucesso": True, "acao": "reiniciar_sincronizador", "iniciado": True})
                    return
                if acao == "limpar_cache":
                    _cache_gzip.clear()
                    self._json_response({"sucesso": True, "acao": "limpar_cache"})
                    return
                if acao == "limpar_log":
                    alvo = self.log_path
                    roteado_para = None
                    if alvo is not None and alvo.is_file():
                        roteado_para = str(alvo.with_name(alvo.name + ".old"))
                        alvo.with_name(alvo.name + ".old").unlink(missing_ok=True)
                        alvo.rename(alvo.with_name(alvo.name + ".old"))
                    self._json_response({"sucesso": True, "acao": "limpar_log", "roteado_para": roteado_para})
                    return
                if acao == "subir_vm":
                    estado = _estado_vm()
                    if estado == "running":
                        self._json_response({"sucesso": True, "acao": acao, "mensagem": "A VM ja estava rodando."})
                        return
                    codigo, saida = _rodar_oculto([VBOXMANAGE, "startvm", VM_NUVEM, "--type", "headless"], 180)
                    self._json_response({
                        "sucesso": codigo == 0,
                        "acao": acao,
                        "mensagem": "VM subindo; a API leva ~30-60s para responder." if codigo == 0 else None,
                        "saida": saida[-400:] if codigo != 0 else "",
                    })
                    return
                if acao == "subir_central":
                    import subprocess as _sp
                    if _porta_aberta(8091):
                        self._json_response({"sucesso": True, "acao": acao, "mensagem": "A Central ja estava rodando na 8091."})
                        return
                    script = _achar_central_monitor()
                    if script is None or not script.is_file():
                        self._json_response({"sucesso": False, "acao": acao, "erro": "nao encontrei o monitor da Central em D:/F:/C:\\supabase-local"}, 500)
                        return
                    pythonw = Path(sys.executable).with_name("pythonw.exe")
                    _sp.Popen(
                        [str(pythonw if pythonw.is_file() else sys.executable), str(script)],
                        cwd=str(script.parent), close_fds=True,
                        creationflags=getattr(_sp, "DETACHED_PROCESS", 0) | getattr(_sp, "CREATE_NEW_PROCESS_GROUP", 0),
                        stdin=_sp.DEVNULL, stdout=_sp.DEVNULL, stderr=_sp.DEVNULL,
                    )
                    for _ in range(15):
                        if _porta_aberta(8091):
                            break
                        time.sleep(1)
                    self._json_response({
                        "sucesso": _porta_aberta(8091),
                        "acao": acao,
                        "mensagem": "Central na 8091." if _porta_aberta(8091) else None,
                        "erro": None if _porta_aberta(8091) else "subiu mas nao abriu a 8091 em 15s",
                    })
                    return
                if acao == "subir_sincronizador":
                    import subprocess as _sp
                    if _processo_rodando("SincronizadorNuvem.exe"):
                        self._json_response({"sucesso": True, "acao": acao, "mensagem": "O sincronizador ja estava rodando."})
                        return
                    if not Path(SINCRONIZADOR_EXE).is_file():
                        self._json_response({"sucesso": False, "acao": acao, "erro": "nao encontrei " + SINCRONIZADOR_EXE}, 500)
                        return
                    _sp.Popen(
                        [SINCRONIZADOR_EXE], cwd=str(Path(SINCRONIZADOR_EXE).parent), close_fds=True,
                        creationflags=getattr(_sp, "DETACHED_PROCESS", 0) | getattr(_sp, "CREATE_NEW_PROCESS_GROUP", 0),
                        stdin=_sp.DEVNULL, stdout=_sp.DEVNULL, stderr=_sp.DEVNULL,
                    )
                    time.sleep(2)
                    self._json_response({"sucesso": _processo_rodando("SincronizadorNuvem.exe"), "acao": acao})
                    return
                if acao == "reparar_funnel":
                    # Remonta as 4 regras que o .bat do Startup nao reaplica:
                    # rota da Central, rota do monitor, realtime (8443) e Postgres (10000).
                    saidas = []
                    for regra in FUNNEL_REGRAS:
                        codigo, saida = _rodar_oculto([TAILSCALE, "funnel", "--bg", "--yes"] + regra, 120)
                        saidas.append({"regra": " ".join(regra), "ok": codigo == 0, "saida": saida[-200:]})
                    depois = _status_funnel()
                    self._json_response({
                        "sucesso": depois["ok"],
                        "acao": acao,
                        "mensagem": depois["detalhe"],
                        "erro": None if depois["ok"] else depois["detalhe"],
                        "regras": saidas,
                    })
                    return
                self._json_response({"sucesso": False, "erro": "acao desconhecida: " + str(acao)}, 400)
            except Exception as e:
                self._json_response({"sucesso": False, "erro": str(e)}, 500)
            return

        if api_path == "codigos-ativacao" and metodo == "GET":
            # Lista os codigos de ativacao por venda (tabela `licencas_ativacao`)
            # para a Central emitir/entregar sem abrir o terminal.
            try:
                import urllib.error
                import urllib.parse
                import urllib.request

                env = _ler_env_local()
                chave = (env.get("SUPABASE_SERVICE_ROLE_KEY")
                         or env.get("SUPABASE_ANON_KEY") or "").strip()
                if not chave:
                    raise RuntimeError(
                        "Sem SUPABASE_SERVICE_ROLE_KEY no .env do servidor."
                    )
                base = _base_supabase(env)
                consulta = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
                try:
                    limite = int((consulta.get("limite") or ["100"])[0])
                except (TypeError, ValueError):
                    limite = 100
                limite = max(1, min(limite, 1000))
                empresa = (consulta.get("empresa") or [""])[0].strip()

                campos = ("codigo,empresa_id,machine_id,observacao,revogado,"
                          "expira_em,usada_por,usada_em,criado_em")

                def _url_listagem(selecao):
                    url = (base + "/rest/v1/licencas_ativacao?select=" + selecao +
                           "&order=criado_em.desc&limit=%d" % limite)
                    if empresa:
                        url += "&empresa_id=eq." + urllib.parse.quote(empresa, safe="")
                    return url

                codigos = None
                # A coluna machine_id existe depois da migracao 023; numa nuvem
                # antiga a listagem ainda funciona, so sem o vinculo exibido.
                for selecao in (campos, campos.replace("machine_id,", "")):
                    req = urllib.request.Request(_url_listagem(selecao), headers={
                        "apikey": chave,
                        "Authorization": "Bearer " + chave,
                        "Accept": "application/json",
                    })
                    try:
                        with urllib.request.urlopen(req, timeout=20) as resp:
                            codigos = json.loads(resp.read().decode("utf-8", "replace"))
                        break
                    except urllib.error.HTTPError as erro:
                        if erro.code == 404:
                            raise RuntimeError(
                                "Tabela licencas_ativacao nao existe na nuvem: rode a "
                                "migracao scripts/migrations/021_codigos_ativacao.sql."
                            )
                        detalhe = erro.read().decode("utf-8", "replace")[:300]
                        if (erro.code == 400 and "machine_id" in detalhe
                                and selecao == campos):
                            continue
                        raise RuntimeError(
                            "A nuvem recusou a listagem de codigos (HTTP %s): %s"
                            % (erro.code, detalhe)
                        )
                import re as _re
                cab_enr = {
                    "apikey": chave,
                    "Authorization": "Bearer " + chave,
                    "Accept": "application/json",
                }
                def _buscar_enr(path_enr):
                    try:
                        req_e = urllib.request.Request(base + path_enr, headers=cab_enr)
                        with urllib.request.urlopen(req_e, timeout=15) as resp_e:
                            return json.loads(resp_e.read().decode("utf-8", "replace")) or []
                    except Exception:
                        return []

                empresas_lista = _buscar_enr("/rest/v1/empresas?select=id,razao_social,nome_fantasia")
                licencas_lista = _buscar_enr("/rest/v1/licencas_instalacao?select=machine_id,machine_name,empresa_id")
                pedidos_lista = _buscar_enr("/rest/v1/licencas_renovacao_pedidos?select=machine_id,machine_name,empresa_id")

                emp_por_id = {str(e.get("id")): e for e in empresas_lista if e.get("id")}
                maq_por_id = {}
                for item in pedidos_lista + licencas_lista:
                    mid_i = str(item.get("machine_id") or "").strip().lower()
                    if not mid_i:
                        continue
                    atual = maq_por_id.get(mid_i, {})
                    if item.get("machine_name"):
                        atual["machine_name"] = item.get("machine_name")
                    if item.get("empresa_id"):
                        atual["empresa_id"] = item.get("empresa_id")
                    maq_por_id[mid_i] = atual

                lista_codigos = codigos or []
                for c in lista_codigos:
                    mid_c = str(c.get("machine_id") or c.get("usada_por") or "").strip().lower()
                    if not mid_c:
                        m_obs = _re.search(r"maquina\s+([a-f0-9]{64})", str(c.get("observacao") or ""), _re.I)
                        if m_obs:
                            mid_c = m_obs.group(1).lower()
                    info_maq = maq_por_id.get(mid_c, {})
                    eid_c = str(c.get("empresa_id") or info_maq.get("empresa_id") or "").strip()
                    info_emp = emp_por_id.get(eid_c, {})
                    c["machine_id_resolvido"] = mid_c or None
                    c["machine_name"] = info_maq.get("machine_name") or ""
                    c["empresa_id_resolvido"] = eid_c or None
                    c["empresa_nome"] = info_emp.get("razao_social") or ""
                    c["empresa_fantasia"] = info_emp.get("nome_fantasia") or ""

                response = {"sucesso": True, "codigos": lista_codigos}
            except Exception as e:
                response = {"sucesso": False, "erro": str(e), "codigos": []}
            self._json_response(response)
            return

        if api_path == "codigos-ativacao" and metodo == "POST":
            # Gera codigos novos (uso unico) PRESOS a um computador: a nuvem so
            # aceita o codigo na maquina cujo ID foi informado aqui. Sem o ID
            # nao gera, porque um codigo sem vinculo ativaria qualquer maquina.
            # Mesmo alfabeto/formato do gerador de terminal
            # (tools/licencas/gerar_codigos_ativacao.js): sem 0/O/1/I.
            try:
                import datetime as _dt
                import secrets as _secrets
                import urllib.error
                import urllib.request

                body = self._corpo_da_requisicao()
                params = json.loads(body.decode("utf-8")) if body else {}
                try:
                    quantidade = int(params.get("quantidade") or 1)
                except (TypeError, ValueError):
                    quantidade = 1
                if quantidade < 1 or quantidade > 200:
                    raise RuntimeError("Informe de 1 a 200 codigos por vez.")
                empresa_id = str(params.get("empresa_id") or "").strip()
                try:
                    dias = int(params.get("dias") or 0)
                except (TypeError, ValueError):
                    dias = 0
                expira_em = None
                if dias > 0:
                    expira_em = (
                        datetime.now(timezone.utc) + _dt.timedelta(days=dias)
                    ).isoformat()

                # ID do computador (obrigatorio): o operador cola o ID que
                # aparece na tela de ativacao e ele vai gravado na coluna
                # machine_id. A nuvem confere esse campo na ativacao e recusa
                # o codigo em qualquer outra maquina.
                import re as _re
                maquina_id = "".join(
                    ch for ch in str(params.get("machine_id") or "").lower()
                    if ch.isalnum()
                )
                if not maquina_id:
                    raise RuntimeError(
                        "Informe o ID do computador que vai usar o codigo (o ID "
                        "de 64 caracteres que aparece na tela de ativacao). Sem "
                        "ele o codigo valeria para qualquer maquina."
                    )
                if not _re.fullmatch(r"[a-f0-9]{64}", maquina_id):
                    raise RuntimeError(
                        "ID do computador invalido: cole o ID completo da tela de "
                        "ativacao (64 caracteres)."
                    )

                env = _ler_env_local()
                chave = (env.get("SUPABASE_SERVICE_ROLE_KEY")
                         or env.get("SUPABASE_ANON_KEY") or "").strip()
                if not chave:
                    raise RuntimeError(
                        "Sem SUPABASE_SERVICE_ROLE_KEY no .env do servidor."
                    )
                base = _base_supabase(env)

                alfabeto = "23456789ABCDEFGHJKLMNPQRSTUVWXYZ"
                observacao = "venda com empresa vinculada" if empresa_id else ""
                observacao = ("maquina " + maquina_id +
                              (" | " + observacao if observacao else ""))
                linhas = []
                exibicao = []
                for _ in range(quantidade):
                    bruto = "".join(_secrets.choice(alfabeto) for _ in range(12))
                    linhas.append({
                        "codigo": bruto,
                        "empresa_id": empresa_id or None,
                        "machine_id": maquina_id,
                        "expira_em": expira_em,
                        "observacao": observacao,
                    })
                    exibicao.append(
                        "EXO-%s-%s-%s" % (bruto[:4], bruto[4:8], bruto[8:])
                    )

                req = urllib.request.Request(
                    base + "/rest/v1/licencas_ativacao",
                    data=json.dumps(linhas).encode("utf-8"),
                    method="POST",
                    headers={
                        "apikey": chave,
                        "Authorization": "Bearer " + chave,
                        "Content-Type": "application/json",
                        "Prefer": "return=minimal",
                    },
                )
                try:
                    with urllib.request.urlopen(req, timeout=30) as resp:
                        resp.read()
                except urllib.error.HTTPError as erro:
                    detalhe = erro.read().decode("utf-8", "replace")[:400]
                    if erro.code == 404:
                        raise RuntimeError(
                            "Tabela licencas_ativacao nao existe na nuvem: rode a "
                            "migracao scripts/migrations/021_codigos_ativacao.sql."
                        )
                    if erro.code == 400 and "machine_id" in detalhe:
                        raise RuntimeError(
                            "A nuvem nao tem a coluna machine_id: rode a migracao "
                            "scripts/migrations/023_codigos_ativacao_maquina.sql."
                        )
                    raise RuntimeError(
                        "A nuvem recusou os codigos (HTTP %s): %s"
                        % (erro.code, detalhe)
                    )
                response = {
                    "sucesso": True,
                    "quantidade": quantidade,
                    "empresa_id": empresa_id,
                    "machine_id": maquina_id,
                    "expira_em": expira_em,
                    "codigos": exibicao,
                    "texto": "\n".join(exibicao),
                }
            except Exception as e:
                response = {"sucesso": False, "erro": str(e)}
            self._json_response(response)
            return

        if api_path == "codigos-ativacao/revogar" and metodo == "POST":
            # Revoga um codigo perdido/vazado sem precisar de SQL manual.
            try:
                import urllib.error
                import urllib.parse
                import urllib.request

                body = self._corpo_da_requisicao()
                params = json.loads(body.decode("utf-8")) if body else {}
                codigo = "".join(
                    ch for ch in str(params.get("codigo") or "").upper()
                    if ch.isalnum()
                )
                if len(codigo) < 8:
                    raise RuntimeError("Codigo invalido.")

                env = _ler_env_local()
                chave = (env.get("SUPABASE_SERVICE_ROLE_KEY")
                         or env.get("SUPABASE_ANON_KEY") or "").strip()
                if not chave:
                    raise RuntimeError(
                        "Sem SUPABASE_SERVICE_ROLE_KEY no .env do servidor."
                    )
                base = _base_supabase(env)
                req = urllib.request.Request(
                    base + "/rest/v1/licencas_ativacao?codigo=eq."
                    + urllib.parse.quote(codigo, safe=""),
                    data=json.dumps({"revogado": True}).encode("utf-8"),
                    method="PATCH",
                    headers={
                        "apikey": chave,
                        "Authorization": "Bearer " + chave,
                        "Content-Type": "application/json",
                        "Prefer": "return=minimal",
                    },
                )
                with urllib.request.urlopen(req, timeout=20) as resp:
                    resp.read()
                response = {"sucesso": True, "codigo": codigo}
            except Exception as e:
                response = {"sucesso": False, "erro": str(e)}
            self._json_response(response)
            return

        if api_path == "licencas-instalacao" and metodo == "GET":
            # Maquinas ativadas: qual computador ficou preso a qual empresa.
            # E o que o suporte confere depois que o cliente digita o codigo.
            try:
                import urllib.error
                import urllib.request

                env = _ler_env_local()
                chave = (env.get("SUPABASE_SERVICE_ROLE_KEY")
                         or env.get("SUPABASE_ANON_KEY") or "").strip()
                if not chave:
                    raise RuntimeError(
                        "Sem SUPABASE_SERVICE_ROLE_KEY no .env do servidor."
                    )
                base = _base_supabase(env)
                cabecalhos = {
                    "apikey": chave,
                    "Authorization": "Bearer " + chave,
                    "Accept": "application/json",
                }

                def _buscar(caminho):
                    req = urllib.request.Request(base + caminho, headers=cabecalhos)
                    with urllib.request.urlopen(req, timeout=20) as resp:
                        return json.loads(resp.read().decode("utf-8", "replace"))

                try:
                    maquinas = _buscar(
                        "/rest/v1/licencas_instalacao?select=machine_id,machine_name,"
                        "empresa_id,emitida_em,expira_em,renovacoes,bloqueada"
                        "&order=expira_em.desc&limit=200"
                    ) or []
                except urllib.error.HTTPError as erro:
                    if erro.code == 404:
                        raise RuntimeError(
                            "Tabela licencas_instalacao nao existe na nuvem: rode a "
                            "migracao scripts/migrations/020_licencas_instalacao.sql."
                        )
                    raise

                try:
                    empresas = _buscar(
                        "/rest/v1/empresas?select=id,razao_social"
                    ) or []
                except Exception:
                    empresas = []
                nomes = {str(e.get("id")): (e.get("razao_social") or "")
                         for e in empresas}

                agora = datetime.now(timezone.utc)
                for m in maquinas:
                    m["empresa_nome"] = nomes.get(str(m.get("empresa_id")), "")
                    try:
                        expira = datetime.fromisoformat(
                            str(m.get("expira_em")).replace("Z", "+00:00")
                        )
                        m["dias_restantes"] = (expira - agora).days
                    except Exception:
                        m["dias_restantes"] = None
                response = {"sucesso": True, "maquinas": maquinas}
            except Exception as e:
                response = {"sucesso": False, "erro": str(e), "maquinas": []}
            self._json_response(response)
            return

        if api_path == "mensalidades" and metodo == "GET":
            try:
                import urllib.error

                base, cabecalhos = _supabase_admin_cfg()
                empresas = _supabase_rest(
                    base, cabecalhos,
                    "/rest/v1/empresas?select=id,razao_social,nome_fantasia,cnpj,email,telefone,configuracoes,updated_at"
                    "&order=razao_social.asc",
                ) or []

                try:
                    maquinas = _supabase_rest(
                        base, cabecalhos,
                        "/rest/v1/licencas_instalacao?select=machine_id,machine_name,empresa_id,emitida_em,expira_em,renovacoes,bloqueada",
                    ) or []
                except urllib.error.HTTPError:
                    maquinas = []

                agora_utc = datetime.now(timezone.utc)
                maquinas_por_emp: dict[str, list] = {}
                for m in maquinas:
                    eid = str(m.get("empresa_id") or "").strip()
                    if not eid:
                        continue
                    try:
                        exp = datetime.fromisoformat(str(m.get("expira_em")).replace("Z", "+00:00"))
                        dias = (exp - agora_utc).days
                    except Exception:
                        dias = None
                    maquinas_por_emp.setdefault(eid, []).append({
                        "machine_id": m.get("machine_id"),
                        "machine_name": m.get("machine_name") or "",
                        "expira_em": m.get("expira_em"),
                        "dias_restantes": dias,
                        "bloqueada": bool(m.get("bloqueada")),
                        "renovacoes": m.get("renovacoes") or 0,
                    })

                comp_atual = _competencia_atual_sp()
                lista = []
                total_em_dia = 0
                total_pendentes = 0
                total_bloqueadas = 0
                receita_prevista = 0.0
                recebido_mes = 0.0

                for emp in empresas:
                    eid = str(emp.get("id") or "")
                    info = _avaliar_mensalidade_empresa(emp.get("configuracoes"))
                    v_mensal = info["valor_mensalidade"]
                    if v_mensal:
                        receita_prevista += v_mensal
                    for reg in info["historico"]:
                        if reg.get("competencia") == comp_atual:
                            v_reg = _parse_float_positivo(reg.get("valor"))
                            if v_reg:
                                recebido_mes += v_reg
                    if info["em_dia"]:
                        total_em_dia += 1
                    else:
                        total_pendentes += 1
                    if info["bloqueado"] or info["situacao"] in ("bloqueada", "inadimplente"):
                        total_bloqueadas += 1

                    lista.append({
                        "id": eid,
                        "razao_social": emp.get("razao_social") or "",
                        "nome_fantasia": emp.get("nome_fantasia") or "",
                        "cnpj": emp.get("cnpj") or "",
                        "email": emp.get("email") or "",
                        "telefone": emp.get("telefone") or "",
                        "updated_at": emp.get("updated_at"),
                        "maquinas": maquinas_por_emp.get(eid, []),
                        **info,
                    })

                response = {
                    "sucesso": True,
                    "competencia_atual": comp_atual,
                    "empresas": lista,
                    "resumo": {
                        "total": len(lista),
                        "em_dia": total_em_dia,
                        "pendentes": total_pendentes,
                        "bloqueadas": total_bloqueadas,
                        "receita_prevista": round(receita_prevista, 2),
                        "recebido_mes": round(recebido_mes, 2),
                    },
                }
            except Exception as e:
                response = {"sucesso": False, "erro": str(e), "empresas": [], "resumo": {}}
            self._json_response(response)
            return

        if api_path == "mensalidades/dar-ok" and metodo == "POST":
            try:
                import re
                import urllib.parse

                body = self._corpo_da_requisicao()
                params = json.loads(body.decode("utf-8")) if body else {}
                empresa_id = str(params.get("empresa_id") or "").strip()
                if not empresa_id:
                    raise RuntimeError("Informe a empresa para confirmar o pagamento.")

                competencia = str(params.get("competencia") or _competencia_atual_sp()).strip()
                if not re.fullmatch(r"\d{4}-(0[1-9]|1[0-2])", competencia):
                    raise RuntimeError("Competência inválida. Use o formato AAAA-MM (ex.: 2026-12).")

                origem = str(params.get("origem") or "manual").strip() or "manual"
                pagamento_id = str(params.get("pagamento_id") or "").strip() or None
                pago_em = str(params.get("pago_em") or "").strip() or None
                avancar_venc = params.get("avancar_vencimento", True)
                atualizar_valor = params.get("atualizar_valor", False)

                base, cabecalhos = _supabase_admin_cfg()
                rows = _supabase_rest(
                    base, cabecalhos,
                    "/rest/v1/empresas?select=id,razao_social,configuracoes&id=eq."
                    + urllib.parse.quote(empresa_id, safe=""),
                ) or []
                if not rows:
                    raise RuntimeError("Empresa não encontrada na nuvem.")

                configs = _parse_configuracoes(rows[0].get("configuracoes"))
                valor_param = _parse_float_positivo(params.get("valor"))
                if params.get("valor") not in (None, "") and valor_param is None:
                    raise RuntimeError("Informe um valor de pagamento válido (> 0).")
                valor_efetivo = valor_param or _parse_float_positivo(
                    configs.get("valor_mensalidade") or configs.get("valorMensalidade")
                )

                historico = _registrar_historico_mensalidade(
                    configs,
                    competencia=competencia,
                    valor=valor_efetivo,
                    pagamento_id=pagamento_id,
                    pago_em=pago_em,
                    origem=origem,
                )
                configs["historico_pagamentos"] = historico
                configs["status_pagamento"] = "pago"
                configs["bloqueado"] = False

                atual_ump = str(configs.get("ultimo_mes_pago") or "").strip()
                if params.get("forcar_ultimo_mes") or not atual_ump or competencia >= atual_ump:
                    configs["ultimo_mes_pago"] = competencia

                if valor_param is not None and (atualizar_valor or not configs.get("valor_mensalidade")):
                    configs["valor_mensalidade"] = valor_param

                if avancar_venc:
                    data_cob = configs.get("data_cobranca") or configs.get("dataCobranca")
                    if data_cob:
                        configs["data_cobranca"] = _avancar_data_cobranca_se_passada(str(data_cob))

                _supabase_rest(
                    base, cabecalhos,
                    "/rest/v1/empresas?id=eq." + urllib.parse.quote(empresa_id, safe=""),
                    metodo="PATCH",
                    payload={
                        "configuracoes": configs,
                        "updated_at": datetime.now(timezone.utc).isoformat(),
                    },
                    prefer="return=minimal",
                )

                # Pagamento confirmado = licenca do computador renovada aqui
                # mesmo, sem esperar o cliente abrir o app.
                try:
                    licencas_renovadas = _renovar_licencas_empresa(
                        base, cabecalhos, empresa_id=empresa_id, dias=30
                    )
                except Exception as erro_renovacao:
                    licencas_renovadas = []
                    self.log_message(
                        "aviso: nao renovei licencas da empresa %s: %s",
                        empresa_id, erro_renovacao,
                    )

                response = {
                    "sucesso": True,
                    "empresa_id": empresa_id,
                    "razao_social": rows[0].get("razao_social") or "",
                    "competencia": competencia,
                    "licencas_renovadas": licencas_renovadas,
                    **_avaliar_mensalidade_empresa(configs),
                }
            except Exception as e:
                response = {"sucesso": False, "erro": str(e)}
            self._json_response(response)
            return

        if api_path == "mensalidades/salvar" and metodo == "POST":
            try:
                import re
                import urllib.parse

                body = self._corpo_da_requisicao()
                params = json.loads(body.decode("utf-8")) if body else {}
                empresa_id = str(params.get("empresa_id") or "").strip()
                if not empresa_id:
                    raise RuntimeError("Informe a empresa.")

                base, cabecalhos = _supabase_admin_cfg()
                rows = _supabase_rest(
                    base, cabecalhos,
                    "/rest/v1/empresas?select=id,razao_social,configuracoes&id=eq."
                    + urllib.parse.quote(empresa_id, safe=""),
                ) or []
                if not rows:
                    raise RuntimeError("Empresa não encontrada na nuvem.")

                configs = _parse_configuracoes(rows[0].get("configuracoes"))

                def _limpar_str(chave: str):
                    if chave not in params:
                        return None, False
                    val = str(params.get(chave) or "").strip()
                    return (val if val else None), True

                data_inicio, tem_di = _limpar_str("data_inicio")
                if tem_di:
                    configs["data_inicio"] = data_inicio

                data_cobranca, tem_dc = _limpar_str("data_cobranca")
                if tem_dc:
                    configs["data_cobranca"] = data_cobranca

                link_pg, tem_lp = _limpar_str("link_pagamento")
                if tem_lp:
                    configs["link_pagamento"] = link_pg

                if "valor_mensalidade" in params:
                    bruto_v = params.get("valor_mensalidade")
                    if bruto_v in (None, ""):
                        configs["valor_mensalidade"] = None
                    else:
                        v_num = _parse_float_positivo(bruto_v)
                        if v_num is None:
                            raise RuntimeError("Informe um valor mensal válido (> 0).")
                        configs["valor_mensalidade"] = v_num

                if "status_pagamento" in params:
                    st = str(params.get("status_pagamento") or "pago").strip().lower()
                    if st not in ("pago", "pendente", "inadimplente"):
                        raise RuntimeError("Status de pagamento inválido.")
                    configs["status_pagamento"] = st

                if "bloqueado" in params:
                    configs["bloqueado"] = bool(params.get("bloqueado"))

                if "ultimo_mes_pago" in params:
                    ump = str(params.get("ultimo_mes_pago") or "").strip()
                    if ump and not re.fullmatch(r"\d{4}-(0[1-9]|1[0-2])", ump):
                        raise RuntimeError("Último mês pago inválido. Use AAAA-MM.")
                    configs["ultimo_mes_pago"] = ump or None

                if "limite_dias_offline" in params:
                    ldo = params.get("limite_dias_offline")
                    if ldo in (None, ""):
                        configs.pop("limite_dias_offline", None)
                    else:
                        try:
                            n = int(ldo)
                            if n < 1 or n > 365:
                                raise ValueError()
                            configs["limite_dias_offline"] = n
                        except (TypeError, ValueError):
                            raise RuntimeError("Limite de dias offline deve ser entre 1 e 365.")

                _supabase_rest(
                    base, cabecalhos,
                    "/rest/v1/empresas?id=eq." + urllib.parse.quote(empresa_id, safe=""),
                    metodo="PATCH",
                    payload={
                        "configuracoes": configs,
                        "updated_at": datetime.now(timezone.utc).isoformat(),
                    },
                    prefer="return=minimal",
                )

                response = {
                    "sucesso": True,
                    "empresa_id": empresa_id,
                    "razao_social": rows[0].get("razao_social") or "",
                    **_avaliar_mensalidade_empresa(configs),
                }
            except Exception as e:
                response = {"sucesso": False, "erro": str(e)}
            self._json_response(response)
            return

        if api_path == "mensalidades/remover-pagamento" and metodo == "POST":
            try:
                import urllib.parse

                body = self._corpo_da_requisicao()
                params = json.loads(body.decode("utf-8")) if body else {}
                empresa_id = str(params.get("empresa_id") or "").strip()
                competencia = str(params.get("competencia") or "").strip()
                pagamento_id = str(params.get("pagamento_id") or "").strip()
                if not empresa_id or not competencia:
                    raise RuntimeError("Informe a empresa e a competência.")

                base, cabecalhos = _supabase_admin_cfg()
                rows = _supabase_rest(
                    base, cabecalhos,
                    "/rest/v1/empresas?select=id,razao_social,configuracoes&id=eq."
                    + urllib.parse.quote(empresa_id, safe=""),
                ) or []
                if not rows:
                    raise RuntimeError("Empresa não encontrada na nuvem.")

                configs = _parse_configuracoes(rows[0].get("configuracoes"))
                chave_alvo = f"pix:{pagamento_id}" if pagamento_id else f"manual:{competencia}"
                atuais = _ler_historico_mensalidade(configs)
                novos = [r for r in atuais if _chave_historico_mensalidade(r) != chave_alvo]
                configs["historico_pagamentos"] = novos

                if params.get("recalcular_ultimo_mes", True):
                    comps = sorted(
                        [r["competencia"] for r in novos if r.get("competencia")],
                    )
                    configs["ultimo_mes_pago"] = comps[-1] if comps else None

                _supabase_rest(
                    base, cabecalhos,
                    "/rest/v1/empresas?id=eq." + urllib.parse.quote(empresa_id, safe=""),
                    metodo="PATCH",
                    payload={
                        "configuracoes": configs,
                        "updated_at": datetime.now(timezone.utc).isoformat(),
                    },
                    prefer="return=minimal",
                )

                response = {
                    "sucesso": True,
                    "empresa_id": empresa_id,
                    **_avaliar_mensalidade_empresa(configs),
                }
            except Exception as e:
                response = {"sucesso": False, "erro": str(e)}
            self._json_response(response)
            return

        if api_path == "codigo-offline" and metodo == "POST":
            try:
                body = self._corpo_da_requisicao()
                params = json.loads(body.decode("utf-8")) if body else {}
                machine_id = params.get("machine_id") or ""
                ate = params.get("ate") or None
                dias = params.get("dias")
                dias_int = int(dias) if dias not in (None, "") and not ate else None
                res_off = _gerar_codigo_offline(machine_id, dias=dias_int, ate=ate)
                response = {"sucesso": True, **res_off}
            except Exception as e:
                response = {"sucesso": False, "erro": str(e)}
            self._json_response(response)
            return

        if api_path == "renovacoes-pedidos" and metodo == "GET":
            try:
                import urllib.error

                base, cabecalhos = _supabase_admin_cfg()
                try:
                    pedidos = _supabase_rest(
                        base, cabecalhos,
                        "/rest/v1/licencas_renovacao_pedidos?select=machine_id,machine_name,"
                        "empresa_id,license_expira_em,status,codigo,codigo_expira_em,"
                        "pedidos,criado_em,atualizado_em,liberado_em"
                        "&order=atualizado_em.desc&limit=100",
                    ) or []
                except urllib.error.HTTPError as erro:
                    if erro.code == 404:
                        response = {
                            "sucesso": True,
                            "tabela_ausente": True,
                            "pedidos": [],
                            "aviso": "Tabela licencas_renovacao_pedidos ainda não existe (migração 024).",
                        }
                        self._json_response(response)
                        return
                    raise

                try:
                    empresas = _supabase_rest(base, cabecalhos, "/rest/v1/empresas?select=id,razao_social") or []
                except Exception:
                    empresas = []
                nomes = {str(e.get("id")): (e.get("razao_social") or "") for e in empresas}
                for p in pedidos:
                    p["empresa_nome"] = nomes.get(str(p.get("empresa_id")), "")
                response = {"sucesso": True, "pedidos": pedidos}
            except Exception as e:
                response = {"sucesso": False, "erro": str(e), "pedidos": []}
            self._json_response(response)
            return

        if api_path == "renovacoes-pedidos/liberar" and metodo == "POST":
            try:
                import urllib.parse

                body = self._corpo_da_requisicao()
                params = json.loads(body.decode("utf-8")) if body else {}
                machine_id = str(params.get("machine_id") or "").strip().lower()
                ate = params.get("ate") or None
                dias = params.get("dias")
                dias_int = int(dias) if dias not in (None, "") and not ate else (None if ate else 30)

                base, cabecalhos = _supabase_admin_cfg()
                if params.get("todos"):
                    alvos = _supabase_rest(
                        base, cabecalhos,
                        "/rest/v1/licencas_renovacao_pedidos?status=eq.pendente&select=machine_id",
                    ) or []
                    machine_ids = [str(a.get("machine_id") or "").strip().lower() for a in alvos if a.get("machine_id")]
                else:
                    if not machine_id:
                        raise RuntimeError("Informe o ID do computador.")
                    machine_ids = [machine_id]

                agora = datetime.now(timezone.utc).isoformat()
                liberados = []
                for mid in machine_ids:
                    res_off = _gerar_codigo_offline(mid, dias=dias_int, ate=ate)
                    _supabase_rest(
                        base, cabecalhos,
                        "/rest/v1/licencas_renovacao_pedidos?machine_id=eq."
                        + urllib.parse.quote(mid, safe=""),
                        metodo="PATCH",
                        payload={
                            "status": "liberado",
                            "codigo": res_off["codigo"],
                            "codigo_expira_em": res_off["expira_em"],
                            "liberado_em": agora,
                            "atualizado_em": agora,
                        },
                        prefer="return=minimal",
                    )
                    liberados.append(res_off)
                response = {"sucesso": True, "liberados": liberados}
            except Exception as e:
                response = {"sucesso": False, "erro": str(e)}
            self._json_response(response)
            return

        if api_path == "licencas-instalacao/atualizar" and metodo == "POST":
            try:
                import re
                import urllib.parse

                body = self._corpo_da_requisicao()
                params = json.loads(body.decode("utf-8")) if body else {}
                machine_id = "".join(
                    ch for ch in str(params.get("machine_id") or "").lower()
                    if ch in "0123456789abcdef"
                )
                if not re.fullmatch(r"[a-f0-9]{64}", machine_id):
                    raise RuntimeError("ID do computador inválido.")

                patch = {"atualizada_em": datetime.now(timezone.utc).isoformat()}
                if "bloqueada" in params:
                    patch["bloqueada"] = bool(params.get("bloqueada"))
                if "empresa_id" in params:
                    eid = str(params.get("empresa_id") or "").strip()
                    patch["empresa_id"] = eid or None

                base, cabecalhos = _supabase_admin_cfg()
                _supabase_rest(
                    base, cabecalhos,
                    "/rest/v1/licencas_instalacao?machine_id=eq."
                    + urllib.parse.quote(machine_id, safe=""),
                    metodo="PATCH",
                    payload=patch,
                    prefer="return=minimal",
                )
                response = {"sucesso": True, "machine_id": machine_id, **patch}
            except Exception as e:
                response = {"sucesso": False, "erro": str(e)}
            self._json_response(response)
            return

        if api_path == "licencas/renovar" and metodo == "POST":
            # Renova a licenca de instalacao (30 dias por padrao) de uma
            # empresa inteira ou de um computador especifico.
            try:
                body = self._corpo_da_requisicao()
                params = json.loads(body.decode("utf-8")) if body else {}
                empresa_id = str(params.get("empresa_id") or "").strip()
                machine_id = str(params.get("machine_id") or "").strip()
                if not empresa_id and not machine_id:
                    raise RuntimeError("Informe a empresa ou o computador.")
                try:
                    dias = int(params.get("dias") or 30)
                except (TypeError, ValueError):
                    dias = 30
                base, cabecalhos = _supabase_admin_cfg()
                renovadas = _renovar_licencas_empresa(
                    base, cabecalhos,
                    empresa_id=empresa_id or None,
                    dias=dias,
                    machine_id=machine_id or None,
                )
                response = {
                    "sucesso": True,
                    "dias": dias,
                    "renovadas": renovadas,
                    "aviso": None if renovadas else
                    "Nenhuma licenca de instalacao encontrada para renovar (o cliente ainda nao ativou o computador?).",
                }
            except Exception as e:
                response = {"sucesso": False, "erro": str(e), "renovadas": []}
            self._json_response(response)
            return

        if api_path == "pix/status" and metodo == "GET":
            # Situacao da conciliacao automatica do Pix (token + ultima rodada).
            with _PIX_LOCK:
                estado = dict(_PIX_ESTADO)
            estado["token_configurado"] = bool(_mp_token())
            estado["sucesso"] = True
            self._json_response(estado)
            return

        if api_path == "pix/conferir" and metodo == "POST":
            # Forca uma conferida agora (o laco em segundo plano faz o mesmo).
            response = _conferir_pagamentos_pix()
            self._json_response(response)
            return

        self._erro(404, "Admin API endpoint nao encontrado: " + caminho)

    def _json_response(self, data: dict, status: int = 200) -> None:
        import json
        from decimal import Decimal
        from datetime import datetime, date

        class CustomEncoder(json.JSONEncoder):
            def default(self, obj):
                if isinstance(obj, Decimal):
                    return float(obj)
                if isinstance(obj, (datetime, date)):
                    return obj.isoformat()
                return super().default(obj)

        body = json.dumps(data, ensure_ascii=False, cls=CustomEncoder).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    # -------------------------------------------------------------- estatico
    def _resolver_arquivo(self, caminho: str) -> Path | None:
        relativo = caminho.lstrip("/")
        alvo = (self.raiz / relativo).resolve()
        try:
            if os.path.commonpath([str(self.raiz.resolve()), str(alvo)]) != str(
                self.raiz.resolve()
            ):
                return None
        except ValueError:
            return None
        if alvo.is_file():
            return alvo
        return None

    def _cache_control_de(self, arquivo: Path) -> str:
        """Cache-Control do arquivo.

        Os do SEM_CACHE continuam `no-cache, no-store` (nunca podem ficar
        guardados), mas AGORA tambem mandam ETag: o navegador revalida com
        304 em vez de baixar de novo. O `no-store` so proibia o ARMazenamento
        reutilizavel; com `no-cache` o 304 ja e permitido, entao o custo da
        visita seguinte cai de ~7,9 MB para ~0.
        """
        if arquivo.name in SEM_CACHE:
            return "no-cache, no-store, must-revalidate"
        if arquivo.suffix.lower() in {".js", ".json", ".wasm", ".html"}:
            # Arquivos do app mudam a cada publicacao. Com max-age=3600 o
            # navegador continuava executando o main.dart.js VELHO por ate 1h
            # depois de uma correcao (sintoma: edito, salvo, recarrego e volta).
            # `no-cache` + ETag = revalida sempre, mas so baixa o corpo se
            # o arquivo tiver mudado de verdade.
            return "no-cache"
        return "public, max-age=3600"

    def _nao_modificado(self, etag: str) -> bool:
        """O cliente ja tem esta versao (If-None-Match / If-Modified-Since)?"""
        if_none_match = self.headers.get("If-None-Match")
        if if_none_match:
            # Aceita lista ("a", "b") e `*`; compara sem o `W/` (fraco).
            alvos = [
                t.strip().lstrip("W/").strip('"')
                for t in if_none_match.split(",")
            ]
            return etag.strip('"') in alvos
        return False

    def _estatico(self, caminho: str, com_corpo: bool) -> None:
        arquivo = self._resolver_arquivo(caminho)

        # Rota do SPA (ex.: /loja, /agenda/slug): devolve o index.html e deixa o
        # Flutter resolver a URL. Sem isso um link direto daria 404.
        if arquivo is None and not Path(caminho).suffix:
            arquivo = self.raiz / "index.html"

        if arquivo is None or not arquivo.is_file():
            self._erro(404, "Nao encontrado")
            return

        dados = arquivo.read_bytes()
        tipo = TIPOS_EXTRAS.get(arquivo.suffix.lower())
        if tipo is None:
            tipo = mimetypes.guess_type(arquivo.name)[0] or "application/octet-stream"

        # ETag derivado do arquivo em disco (mtime + tamanho): muda so quando
        # o arquivo muda, entao uma publicacao nova continua aparecendo na hora.
        #
        # SEM isto o `no-cache` abaixo nao servia para nada: o navegador pedia
        # de novo o arquivo INTEIRO a cada visita (main.dart.js + canvaskit
        # somam ~7,9 MB gzip) porque nao havia como revalidar com 304. E o
        # `no-store` do SEM_CACHE impedia ate o 304.
        st = arquivo.stat()
        etag = '"%x-%x"' % (int(st.st_mtime), st.st_size)
        cache = self._cache_control_de(arquivo)

        # Revalidacao barata: o navegador manda If-None-Match e, se nao mudou,
        # devolvemos 304 sem corpo — a visita seguinte custa ~0 bytes.
        if self._nao_modificado(etag):
            self.send_response(304)
            self.send_header("ETag", etag)
            self.send_header("Cache-Control", cache)
            self.send_header("Vary", "Accept-Encoding")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.end_headers()
            return

        dados, comprimido = _comprimir_arquivo(
            arquivo, dados, tipo, self._aceita_gzip()
        )

        self.send_response(200)
        self.send_header("Content-Type", tipo)
        if comprimido:
            self.send_header("Content-Encoding", "gzip")
            self.send_header("Vary", "Accept-Encoding")
        self.send_header("Content-Length", str(len(dados)))
        self.send_header("ETag", etag)
        self.send_header("Cache-Control", cache)
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        if com_corpo:
            self.wfile.write(dados)

    # ---------------------------------------------------------------- erros
    def _erro(self, status: int, mensagem: str) -> None:
        dados = mensagem.encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(dados)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(dados)


def _console(mensagem: str) -> None:
    """print seguro: sob `pythonw` sys.stdout pode ser None."""
    try:
        if sys.stdout is not None:
            print(mensagem)
            sys.stdout.flush()
    except (AttributeError, OSError):
        pass


def main() -> int:
    base = Path(__file__).resolve().parent.parent
    parser = argparse.ArgumentParser(description="Portal + API na mesma origem")
    parser.add_argument("--porta", type=int, default=8090)
    parser.add_argument("--raiz", default=str(base / "build" / "web"))
    parser.add_argument("--api-host", default="127.0.0.1")
    parser.add_argument("--api-porta", type=int, default=8001)
    parser.add_argument("--log", default=str(base / "logs" / "portal_nuvem.log"))
    args = parser.parse_args()

    raiz = Path(args.raiz).resolve()
    if not (raiz / "index.html").is_file():
        _console("ERRO: nao encontrei index.html em %s" % raiz)
        _console("Rode 'flutter build web --release' antes de subir o portal.")
        return 1

    log_path = Path(args.log) if args.log else None
    if log_path is not None:
        try:
            log_path.parent.mkdir(parents=True, exist_ok=True)
        except OSError:
            log_path = None

    ServidorPortal.raiz = raiz
    ServidorPortal.api_host = args.api_host
    ServidorPortal.api_port = args.api_porta
    ServidorPortal.log_path = log_path

    # Confirma sozinho o Pix pago no Mercado Pago e renova a licenca, sem
    # depender de alguem abrir o app ou clicar no portal.
    _iniciar_conciliacao_pix()

    servidor = ThreadingHTTPServer(("127.0.0.1", args.porta), ServidorPortal)
    servidor.daemon_threads = True
    _console(
        "Portal na porta %d | raiz=%s | api=http://%s:%d"
        % (args.porta, raiz, args.api_host, args.api_porta)
    )
    _console("Abra https://exodosystems.tail9b4943.ts.net (Funnel HTTPS).")
    try:
        servidor.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        servidor.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
