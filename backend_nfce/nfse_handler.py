"""
Handler de emissão, consulta e cancelamento de NFS-e no Padrão Nacional
(SEFIN Nacional / ADN) usando o certificado digital A1 (.pfx) via mTLS + XMLDSig.
"""

import base64
import gzip
import os
import re
import tempfile
import uuid
from datetime import datetime, timezone, timedelta
from typing import Any, Dict, Optional, Tuple

import requests
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.serialization import pkcs12
from lxml import etree
from signxml import XMLSigner, methods

NS_NFSE = "http://www.sped.fazenda.gov.br/nfse"
BRT = timezone(timedelta(hours=-3))


def _digits(value: Optional[str]) -> str:
    return re.sub(r"\D", "", value or "")


def _normalizar_ctrib_nac(codigo: Optional[str]) -> str:
    """Normaliza código de serviço (ex: '12.01' -> '120100', '010701' -> '010701')."""
    d = _digits(codigo)
    if len(d) == 6:
        return d
    if len(d) == 4:
        return d + "00"
    if len(d) < 6:
        return d.ljust(6, "0")
    return d[:6]


def _extrair_pem_de_pfx_base64(
    cert_base64: str, senha: str
) -> Tuple[bytes, bytes, Any]:
    """Carrega .pfx (base64, caminho local ou URL) e devolve (cert_pem, key_pem, cert_obj)."""
    if not cert_base64 or not cert_base64.strip():
        raise ValueError("Certificado digital (base64) não informado.")

    valor = cert_base64.strip()
    if valor.startswith("http://") or valor.startswith("https://"):
        r = requests.get(valor, timeout=20)
        r.raise_for_status()
        pfx_bytes = r.content
    elif os.path.exists(valor):
        with open(valor, "rb") as f:
            pfx_bytes = f.read()
    else:
        if "," in valor and valor.startswith("data:"):
            valor = valor.split(",", 1)[1]
        pfx_bytes = base64.b64decode(valor)

    pwd = senha.encode("utf-8") if senha else None
    private_key, cert, _ = pkcs12.load_key_and_certificates(pfx_bytes, pwd)
    if private_key is None or cert is None:
        raise ValueError("Certificado A1 inválido ou senha incorreta.")

    key_pem = private_key.private_bytes(
        encoding=serialization.Encoding.PEM,
        format=serialization.PrivateFormat.PKCS8,
        encryption_algorithm=serialization.NoEncryption(),
    )
    cert_pem = cert.public_bytes(serialization.Encoding.PEM)

    return cert_pem, key_pem, cert


def _assinar_xml(
    root: etree._Element,
    reference_id: str,
    cert_pem: bytes,
    key_pem: bytes,
) -> bytes:
    """Assina o elemento XML com XMLDSig Enveloped (RSA-SHA256)."""
    signer = XMLSigner(
        method=methods.enveloped,
        signature_algorithm="rsa-sha256",
        digest_algorithm="sha256",
        c14n_algorithm="http://www.w3.org/TR/2001/REC-xml-c14n-20010315",
    )
    signed = signer.sign(
        root,
        key=key_pem,
        cert=cert_pem,
        reference_uri=f"#{reference_id}",
    )
    return etree.tostring(
        signed, xml_declaration=True, encoding="UTF-8", standalone=False
    )


def _gzip_base64(data: bytes) -> str:
    compressed = gzip.compress(data)
    return base64.b64encode(compressed).decode("ascii")


def _gunzip_base64(b64_str: str) -> str:
    raw = base64.b64decode(b64_str)
    return gzip.decompress(raw).decode("utf-8", errors="replace")


def _base_url_sefin(ambiente: int) -> str:
    # ambiente: 1 = Produção, 2 = Homologação (Produção Restrita)
    if int(ambiente) == 1:
        return "https://sefin.nfse.gov.br/SefinNacional"
    return "https://sefin.producaorestrita.nfse.gov.br/SefinNacional"


def _formatar_erros_sefin(resp: requests.Response) -> str:
    try:
        data = resp.json()
    except Exception:
        texto = re.sub(r"<style[^>]*>.*?</style>", " ", resp.text, flags=re.S | re.I)
        texto = re.sub(r"<[^>]+>", " ", texto)
        texto = re.sub(r"\s+", " ", texto).strip()
        if resp.status_code == 403:
            return (
                "HTTP 403 - Acesso negado pela SEFIN Nacional. "
                "Verifique se o Certificado A1 (ICP-Brasil) é válido, pertence ao CNPJ emitente "
                "e se a empresa já foi habilitada no Emissor Nacional "
                "(em Homologação, acesse https://www.producaorestrita.nfse.gov.br/EmissorNacional com o certificado). "
                f"Detalhe: {texto[:200]}"
            )
        return f"HTTP {resp.status_code}: {texto[:400]}"

    if isinstance(data, dict):
        erros = data.get("erros") or data.get("Erros") or []
        if isinstance(erros, list) and erros:
            msgs = []
            for e in erros:
                if isinstance(e, dict):
                    cod = e.get("Codigo") or e.get("codigo") or ""
                    desc = e.get("Descricao") or e.get("descricao") or ""
                    comp = e.get("Complemento") or e.get("complemento") or ""
                    part = f"[{cod}] {desc}".strip()
                    if comp:
                        part += f" ({comp})"
                    msgs.append(part)
                else:
                    msgs.append(str(e))
            return " | ".join(msgs)
        for key in ("mensagem", "message", "detail", "title"):
            if data.get(key):
                return f"HTTP {resp.status_code}: {data[key]}"
    return f"HTTP {resp.status_code}: {resp.text[:500]}"


def _extrair_dados_xml_nfse(xml_str: str) -> Dict[str, Any]:
    out: Dict[str, Any] = {}
    try:
        root = etree.fromstring(xml_str.encode("utf-8"))
        for tag, key in (
            ("nNFSe", "numero_nfse"),
            ("nDFSe", "numero_dfse"),
            ("cStat", "cstat"),
            ("dhProc", "data_autorizacao"),
            ("nProt", "protocolo"),
        ):
            el = root.find(f".//{{{NS_NFSE}}}{tag}")
            if el is None:
                el = root.find(f".//{tag}")
            if el is not None and el.text:
                out[key] = el.text.strip()
        inf = root.find(f".//{{{NS_NFSE}}}infNFSe")
        if inf is not None and inf.get("Id"):
            inf_id = inf.get("Id", "")
            if inf_id.startswith("NFS"):
                out.setdefault("chave_acesso", inf_id[3:])
    except Exception:
        pass
    return out


def _montar_xml_dps(req: Dict[str, Any]) -> Tuple[etree._Element, str]:
    empresa = req.get("empresa") or {}
    tomador = req.get("tomador") or {}
    servico = req.get("servico") or {}

    ambiente = int(empresa.get("ambiente") or req.get("ambiente") or 2)
    cnpj = _digits(empresa.get("cnpj")).zfill(14)[:14]
    if len(cnpj) != 14 or cnpj == "00000000000000":
        raise ValueError("CNPJ do emitente inválido.")

    c_mun = _digits(empresa.get("codigo_municipio") or empresa.get("codigoIBGE"))
    if len(c_mun) != 7:
        raise ValueError(
            "Código IBGE do município da empresa deve ter 7 dígitos (ex: 3549904)."
        )

    im = _digits(empresa.get("inscricao_municipal"))
    serie = str(req.get("serie") or "1").strip()[:5]
    serie_num = _digits(serie) or "1"
    n_dps = str(req.get("numero_dps") or int(datetime.now().strftime("%H%M%S")))
    n_dps_digits = _digits(n_dps) or "1"

    id_dps = f"DPS{c_mun}2{cnpj}{serie_num.zfill(5)}{n_dps_digits.zfill(15)}"

    agora = datetime.now(BRT)
    dh_emi = agora.strftime("%Y-%m-%dT%H:%M:%S-03:00")
    d_compet = agora.strftime("%Y-%m-%d")

    root = etree.Element(f"{{{NS_NFSE}}}DPS", nsmap={None: NS_NFSE}, versao="1.00")
    inf = etree.SubElement(root, f"{{{NS_NFSE}}}infDPS", Id=id_dps)

    etree.SubElement(inf, f"{{{NS_NFSE}}}tpAmb").text = str(ambiente)
    etree.SubElement(inf, f"{{{NS_NFSE}}}dhEmi").text = dh_emi
    etree.SubElement(inf, f"{{{NS_NFSE}}}verAplic").text = "SistemaExodo_1.0"
    etree.SubElement(inf, f"{{{NS_NFSE}}}serie").text = serie_num
    etree.SubElement(inf, f"{{{NS_NFSE}}}nDPS").text = n_dps_digits
    etree.SubElement(inf, f"{{{NS_NFSE}}}dCompet").text = d_compet
    etree.SubElement(inf, f"{{{NS_NFSE}}}tpEmit").text = "1"
    etree.SubElement(inf, f"{{{NS_NFSE}}}cLocEmi").text = c_mun

    # Prestador
    prest = etree.SubElement(inf, f"{{{NS_NFSE}}}prest")
    etree.SubElement(prest, f"{{{NS_NFSE}}}CNPJ").text = cnpj
    if im:
        etree.SubElement(prest, f"{{{NS_NFSE}}}IM").text = im

    crt = str(empresa.get("crt") or "1")
    reg_trib = etree.SubElement(prest, f"{{{NS_NFSE}}}regTrib")
    if crt in ("1", "2"):
        etree.SubElement(reg_trib, f"{{{NS_NFSE}}}opSimpNac").text = "3"
        etree.SubElement(reg_trib, f"{{{NS_NFSE}}}regApTribSN").text = "1"
    else:
        etree.SubElement(reg_trib, f"{{{NS_NFSE}}}opSimpNac").text = "1"
    etree.SubElement(reg_trib, f"{{{NS_NFSE}}}regEspTrib").text = "0"

    # Tomador (opcional se consumidor final não identificado)
    doc_toma = _digits(tomador.get("cpf_cnpj"))
    nome_toma = (tomador.get("nome") or "").strip()
    if len(doc_toma) in (11, 14) and doc_toma != "00000000000" and doc_toma != "00000000000000":
        toma = etree.SubElement(inf, f"{{{NS_NFSE}}}toma")
        if len(doc_toma) == 14:
            etree.SubElement(toma, f"{{{NS_NFSE}}}CNPJ").text = doc_toma
        else:
            etree.SubElement(toma, f"{{{NS_NFSE}}}CPF").text = doc_toma
        etree.SubElement(toma, f"{{{NS_NFSE}}}xNome").text = (nome_toma or "Tomador")[:300]

    # Serviço
    serv = etree.SubElement(inf, f"{{{NS_NFSE}}}serv")
    loc_prest = etree.SubElement(serv, f"{{{NS_NFSE}}}locPrest")
    etree.SubElement(loc_prest, f"{{{NS_NFSE}}}cLocPrest").text = c_mun

    c_serv = etree.SubElement(serv, f"{{{NS_NFSE}}}cServ")
    c_trib_nac = _normalizar_ctrib_nac(servico.get("codigo"))
    etree.SubElement(c_serv, f"{{{NS_NFSE}}}cTribNac").text = c_trib_nac
    desc = (servico.get("descricao") or "Prestação de serviços").strip()[:2000]
    etree.SubElement(c_serv, f"{{{NS_NFSE}}}xDescServ").text = desc

    # Valores
    v_serv = float(servico.get("valor_servicos") or 0)
    p_aliq = float(servico.get("aliquota_iss") or 0)
    iss_retido = bool(servico.get("iss_retido", False))

    valores = etree.SubElement(inf, f"{{{NS_NFSE}}}valores")
    v_serv_prest = etree.SubElement(valores, f"{{{NS_NFSE}}}vServPrest")
    etree.SubElement(v_serv_prest, f"{{{NS_NFSE}}}vServ").text = f"{v_serv:.2f}"

    trib = etree.SubElement(valores, f"{{{NS_NFSE}}}trib")
    trib_mun = etree.SubElement(trib, f"{{{NS_NFSE}}}tribMun")
    etree.SubElement(trib_mun, f"{{{NS_NFSE}}}tribISSQN").text = "1"
    etree.SubElement(trib_mun, f"{{{NS_NFSE}}}tpRetISSQN").text = "2" if iss_retido else "1"
    if p_aliq > 0 and (crt not in ("1", "2") or iss_retido):
        etree.SubElement(trib_mun, f"{{{NS_NFSE}}}pAliq").text = f"{p_aliq:.2f}"

    tot_trib = etree.SubElement(trib, f"{{{NS_NFSE}}}totTrib")
    etree.SubElement(tot_trib, f"{{{NS_NFSE}}}indTotTrib").text = "0"

    return root, id_dps


def _post_mtls(
    url: str, payload: Dict[str, Any], cert_pem: bytes, key_pem: bytes, timeout: int = 45
) -> requests.Response:
    with tempfile.TemporaryDirectory(prefix="exodo_nfse_") as tmpdir:
        cert_path = os.path.join(tmpdir, "cert.pem")
        key_path = os.path.join(tmpdir, "key.pem")
        with open(cert_path, "wb") as fc:
            fc.write(cert_pem)
        with open(key_path, "wb") as fk:
            fk.write(key_pem)
        return requests.post(
            url,
            json=payload,
            cert=(cert_path, key_path),
            headers={
                "Content-Type": "application/json",
                "Accept": "application/json",
                "User-Agent": "SistemaExodo/1.0",
            },
            timeout=timeout,
        )


def _get_mtls(
    url: str, cert_pem: bytes, key_pem: bytes, timeout: int = 30
) -> requests.Response:
    with tempfile.TemporaryDirectory(prefix="exodo_nfse_") as tmpdir:
        cert_path = os.path.join(tmpdir, "cert.pem")
        key_path = os.path.join(tmpdir, "key.pem")
        with open(cert_path, "wb") as fc:
            fc.write(cert_pem)
        with open(key_path, "wb") as fk:
            fk.write(key_pem)
        return requests.get(
            url,
            cert=(cert_path, key_path),
            headers={
                "Accept": "application/json",
                "User-Agent": "SistemaExodo/1.0",
            },
            timeout=timeout,
        )


def emitir_nfse_nacional(req: Dict[str, Any]) -> Dict[str, Any]:
    empresa = req.get("empresa") or {}
    cert_b64 = empresa.get("certificado_base64") or ""
    senha = empresa.get("senha_certificado") or ""
    ambiente = int(empresa.get("ambiente") or req.get("ambiente") or 2)

    cert_pem, key_pem, _ = _extrair_pem_de_pfx_base64(cert_b64, senha)
    dps_root, id_dps = _montar_xml_dps(req)
    xml_assinado = _assinar_xml(dps_root, id_dps, cert_pem, key_pem)
    dps_b64 = _gzip_base64(xml_assinado)

    url = f"{_base_url_sefin(ambiente)}/nfse"
    resp = _post_mtls(url, {"dpsXmlGZipB64": dps_b64}, cert_pem, key_pem)

    if 200 <= resp.status_code < 300:
        data = resp.json() if resp.content else {}
        chave = data.get("chaveAcesso") or data.get("chave_acesso")
        xml_nfse_str = None
        extra: Dict[str, Any] = {}
        if data.get("nfseXmlGZipB64"):
            xml_nfse_str = _gunzip_base64(data["nfseXmlGZipB64"])
            extra = _extrair_dados_xml_nfse(xml_nfse_str)

        return {
            "sucesso": True,
            "numero_nfse": extra.get("numero_nfse") or data.get("nNFSe"),
            "chave_acesso": chave or extra.get("chave_acesso"),
            "protocolo": extra.get("protocolo") or id_dps,
            "id_dps": id_dps,
            "xml_nfse": xml_nfse_str,
            "mensagem": "NFS-e autorizada pela SEFIN Nacional.",
            "resposta": data,
        }

    return {
        "sucesso": False,
        "mensagem": _formatar_erros_sefin(resp),
        "status_http": resp.status_code,
    }


def consultar_nfse_nacional(req: Dict[str, Any]) -> Dict[str, Any]:
    empresa = req.get("empresa") or {}
    cert_b64 = empresa.get("certificado_base64") or ""
    senha = empresa.get("senha_certificado") or ""
    ambiente = int(empresa.get("ambiente") or req.get("ambiente") or 2)
    chave = (req.get("chave_acesso") or "").strip()

    if not chave:
        return {"sucesso": False, "mensagem": "Chave de acesso não informada."}

    cert_pem, key_pem, _ = _extrair_pem_de_pfx_base64(cert_b64, senha)
    url = f"{_base_url_sefin(ambiente)}/nfse/{chave}"
    resp = _get_mtls(url, cert_pem, key_pem)

    if 200 <= resp.status_code < 300:
        data = resp.json() if resp.content else {}
        extra: Dict[str, Any] = {}
        if data.get("nfseXmlGZipB64"):
            xml_str = _gunzip_base64(data["nfseXmlGZipB64"])
            extra = _extrair_dados_xml_nfse(xml_str)
        return {
            "sucesso": True,
            "status": "autorizado",
            "chave_acesso": data.get("chaveAcesso") or chave,
            "numero_nfse": extra.get("numero_nfse"),
            "protocolo": extra.get("protocolo"),
            "resposta": data,
        }

    return {
        "sucesso": False,
        "mensagem": _formatar_erros_sefin(resp),
        "status_http": resp.status_code,
    }


def cancelar_nfse_nacional(req: Dict[str, Any]) -> Dict[str, Any]:
    empresa = req.get("empresa") or {}
    cert_b64 = empresa.get("certificado_base64") or ""
    senha = empresa.get("senha_certificado") or ""
    ambiente = int(empresa.get("ambiente") or req.get("ambiente") or 2)
    chave = (req.get("chave_acesso") or "").strip()
    motivo = (req.get("motivo") or "Cancelamento solicitado pelo emitente").strip()[:255]

    if not chave:
        return {
            "sucesso": False,
            "mensagem": "Chave de acesso obrigatória para cancelar na NFS-e Nacional.",
        }

    cnpj = _digits(empresa.get("cnpj")).zfill(14)[:14]
    cert_pem, key_pem, _ = _extrair_pem_de_pfx_base64(cert_b64, senha)

    tp_evento = "101101"
    n_seq = "001"
    id_evento = f"PRE{chave}{tp_evento}{n_seq}"

    root = etree.Element(
        f"{{{NS_NFSE}}}pedRegEvento", nsmap={None: NS_NFSE}, versao="1.00"
    )
    inf = etree.SubElement(root, f"{{{NS_NFSE}}}infPedReg", Id=id_evento)
    etree.SubElement(inf, f"{{{NS_NFSE}}}tpAmb").text = str(ambiente)
    etree.SubElement(inf, f"{{{NS_NFSE}}}verAplic").text = "SistemaExodo_1.0"
    etree.SubElement(inf, f"{{{NS_NFSE}}}dhEvento").text = datetime.now(BRT).strftime(
        "%Y-%m-%dT%H:%M:%S-03:00"
    )
    etree.SubElement(inf, f"{{{NS_NFSE}}}CNPJAutor").text = cnpj
    etree.SubElement(inf, f"{{{NS_NFSE}}}chNFSe").text = chave
    etree.SubElement(inf, f"{{{NS_NFSE}}}nPedRegEvento").text = "1"

    e101101 = etree.SubElement(inf, f"{{{NS_NFSE}}}e101101")
    etree.SubElement(e101101, f"{{{NS_NFSE}}}xDesc").text = "Cancelamento de NFS-e"
    etree.SubElement(e101101, f"{{{NS_NFSE}}}cMotivo").text = "1"
    etree.SubElement(e101101, f"{{{NS_NFSE}}}xMotivo").text = motivo

    xml_assinado = _assinar_xml(root, id_evento, cert_pem, key_pem)
    evento_b64 = _gzip_base64(xml_assinado)

    url = f"{_base_url_sefin(ambiente)}/nfse/{chave}/eventos"
    resp = _post_mtls(
        url, {"pedidoRegistroEventoXmlGZipB64": evento_b64}, cert_pem, key_pem
    )

    if 200 <= resp.status_code < 300:
        data = resp.json() if resp.content else {}
        return {
            "sucesso": True,
            "protocolo": id_evento,
            "mensagem": "NFS-e cancelada na SEFIN Nacional.",
            "resposta": data,
        }

    return {
        "sucesso": False,
        "mensagem": _formatar_erros_sefin(resp),
        "status_http": resp.status_code,
    }
