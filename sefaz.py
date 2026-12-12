#!/usr/bin/env python3
"""Consulta a disponibilidade dos serviços da NF-e no portal da SEFAZ.

Imprime um JSON no stdout com a situação de cada autorizador e de cada UF.
Usa só a biblioteca padrão do Python, para rodar no Omarchy sem instalar nada.

TLS: o portal manda o certificado sem a cadeia completa (o intermediário
aponta para uma raiz que não está no repositório de CAs do sistema). Em vez
de desligar a verificação, este script faz o que os navegadores fazem:
baixa o certificado emissor indicado no próprio certificado (AIA), confere
com `openssl verify` que ele é assinado por uma raiz confiável do sistema,
guarda em cache e repete a conexão com a verificação completa.
"""

import argparse
import hashlib
import http.cookiejar
import html.parser
import json
import os
import re
import signal
import socket
import ssl
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

URL = ("https://www.nfe.fazenda.gov.br/portal/disponibilidade.aspx"
       "?versao=0.00&tipoConteudo=P2c98tUpxrI=")
USER_AGENT = "omarchy-monitor-sefaz/1.0"
# O portal (ASP.NET) grava um cookie e redireciona para a mesma página;
# sem guardar o cookie a resposta vira um loop de 302.
CABECALHOS = {
    "User-Agent": "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 "
                  "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
    "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
    "Accept-Language": "pt-BR,pt;q=0.9,en;q=0.8",
}
TIMEOUT = 20
LIMITE_TOTAL = 75
# URL do emissor para quando o Python não consegue ler a cadeia recebida
# (get_unverified_chain só existe a partir do 3.13).
AIA_FALLBACK = ["http://yr.i.lencr.org/"]
AIA_MAX_BYTES = 64 * 1024

ESTADOS = {
    "AC": "Acre", "AL": "Alagoas", "AM": "Amazonas", "AP": "Amapá",
    "BA": "Bahia", "CE": "Ceará", "DF": "Distrito Federal",
    "ES": "Espírito Santo", "GO": "Goiás", "MA": "Maranhão",
    "MG": "Minas Gerais", "MS": "Mato Grosso do Sul", "MT": "Mato Grosso",
    "PA": "Pará", "PB": "Paraíba", "PE": "Pernambuco", "PI": "Piauí",
    "PR": "Paraná", "RJ": "Rio de Janeiro", "RN": "Rio Grande do Norte",
    "RO": "Rondônia", "RR": "Roraima", "RS": "Rio Grande do Sul",
    "SC": "Santa Catarina", "SE": "Sergipe", "SP": "São Paulo",
    "TO": "Tocantins",
}
AUTORIZADOR_PROPRIO = {"AM", "BA", "GO", "MG", "MS", "MT", "PE", "PR", "RS", "SP"}
CONTINGENCIA_SVC_RS = {"AM", "BA", "GO", "MA", "MS", "MT", "PE", "PR"}

# Colunas do portal depois do nome do autorizador. "Tempo médio" não tem
# semáforo e é ignorada por não ter imagem.
SERVICOS = ["Autorização", "Retorno", "Inutilização", "Protocolo",
            "Status", "Tempo médio", "Cadastro", "Evento"]


def autorizador(uf):
    if uf in AUTORIZADOR_PROPRIO:
        return uf
    return "SVAN" if uf == "MA" else "SVRS"


def contingencia(uf):
    return "SVC-RS" if uf in CONTINGENCIA_SVC_RS else "SVC-AN"


# ---------------------------------------------------------------- HTML

class _Tabela(html.parser.HTMLParser):
    """Junta as linhas <tr> como listas de células (texto, imagens)."""

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.linhas = []
        self.textos = []
        self._linha = None
        self._celula = None

    def handle_starttag(self, tag, attrs):
        if tag == "tr":
            self._linha = []
        elif tag == "td" and self._linha is not None:
            self._celula = {"texto": "", "imgs": []}
            self._linha.append(self._celula)
        elif tag == "img" and self._celula is not None:
            a = dict(attrs)
            info = " ".join(a.get(k) or "" for k in ("src", "alt", "title"))
            self._celula["imgs"].append(info.lower())

    def handle_endtag(self, tag):
        if tag == "td":
            self._celula = None
        elif tag == "tr":
            if self._linha:
                self.linhas.append(self._linha)
            self._linha = None
            self._celula = None

    def handle_data(self, data):
        self.textos.append(data)
        if self._celula is not None:
            self._celula["texto"] += data


def _estado_img(info):
    if "vermelh" in info:
        return "fora"
    if "amarel" in info:
        return "instavel"
    if "verd" in info:
        return "ok"
    return None


def ler_pagina(texto_html):
    p = _Tabela()
    p.feed(texto_html)
    p.close()
    tabela = {}
    for linha in p.linhas:
        if len(linha) < 2:
            continue
        nome = " ".join(linha[0]["texto"].split())
        if not nome:
            continue
        servicos = []
        for i, celula in enumerate(linha[1:]):
            if not celula["imgs"]:
                continue
            estado = _estado_img(celula["imgs"][0])
            if estado is None:
                continue
            nome_servico = SERVICOS[i] if i < len(SERVICOS) else "Serviço %d" % (i + 1)
            servicos.append({"nome": nome_servico, "estado": estado})
        if servicos:
            tabela[nome] = servicos
    texto = " ".join(" ".join(p.textos).split())
    achado = re.search(r"Última Verificação:\s*\d{2}/\d{2}/\d{4}\s+(\d{2}:\d{2})", texto)
    return tabela, (achado.group(1) if achado else "")


def _resumo_linha(servicos):
    if not servicos:
        return "--"
    estados = [s["estado"] for s in servicos]
    if "fora" in estados:
        return "Fora"
    if "instavel" in estados:
        return "Instável"
    return "OK"


def situacao_uf(uf, tabela):
    aut = autorizador(uf)
    cont = contingencia(uf)
    servicos = tabela.get(aut, [])
    fora = [s["nome"] for s in servicos if s["estado"] == "fora"]
    instaveis = [s["nome"] for s in servicos if s["estado"] == "instavel"]
    ok = [s["nome"] for s in servicos if s["estado"] == "ok"]
    total = len(servicos)
    if total == 0:
        status, rotulo, resumo = "cinza", "Sem dados", "O portal não trouxe a linha do autorizador %s." % aut
    elif len(fora) == total:
        status, rotulo, resumo = "vermelho", "Fora do ar", "Nenhum serviço disponível."
    elif fora:
        status, rotulo = "vermelho", "Parcialmente fora"
        resumo = "%d de %d disponíveis. Fora: %s" % (total - len(fora), total, ", ".join(fora))
    elif instaveis:
        status, rotulo = "amarelo", "Instável"
        resumo = "%d de %d normais. Alerta: %s" % (len(ok), total, ", ".join(instaveis))
    else:
        status, rotulo, resumo = "verde", "Online", "Todos os %d serviços normais." % total
    return {
        "uf": uf, "nome": ESTADOS[uf], "autorizador": aut,
        "contingencia": cont, "contingenciaTexto": _resumo_linha(tabela.get(cont, [])),
        "status": status, "rotulo": rotulo, "resumo": resumo,
        "servicos": servicos, "ok": len(ok), "total": total,
    }


# ---------------------------------------------------------------- TLS

def _cache_dir():
    base = os.environ.get("XDG_CACHE_HOME") or os.path.expanduser("~/.cache")
    caminho = os.path.join(base, "omarchy-monitor-sefaz", "emissores")
    os.makedirs(caminho, mode=0o700, exist_ok=True)
    return caminho


def _contexto(cafile, extras):
    ctx = ssl.create_default_context(cafile=cafile)
    # O servidor do portal ainda exige renegociação legada.
    ctx.options |= getattr(ssl, "OP_LEGACY_SERVER_CONNECT", 0x4)
    for pem in extras:
        ctx.load_verify_locations(cadata=pem)
    return ctx


def _emissores_em_cache():
    pasta = _cache_dir()
    pems = []
    for nome in sorted(os.listdir(pasta)):
        if nome.endswith(".pem"):
            with open(os.path.join(pasta, nome), encoding="ascii") as f:
                pems.append(f.read())
    return pems


def _urls_aia(der):
    """URLs caIssuers (OID 1.3.6.1.5.5.7.48.2) dentro de um certificado DER."""
    urls = []
    marca = b"\x06\x08\x2b\x06\x01\x05\x05\x07\x30\x02\x86"
    inicio = 0
    while True:
        i = der.find(marca, inicio)
        if i < 0:
            return urls
        n = der[i + len(marca)]
        if n < 0x80:
            url = der[i + len(marca) + 1:i + len(marca) + 1 + n]
            if url.startswith(b"http://") or url.startswith(b"https://"):
                urls.append(url.decode("ascii", "replace"))
        inicio = i + 1


def _cadeia_recebida(host, port):
    """Lê os certificados que o servidor manda, sem enviar nenhum dado.

    Só serve para descobrir a URL do emissor que falta; nada desta conexão
    é usado como confiável.
    """
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    ctx.options |= getattr(ssl, "OP_LEGACY_SERVER_CONNECT", 0x4)
    with socket.create_connection((host, port), timeout=TIMEOUT) as s:
        with ctx.wrap_socket(s, server_hostname=host) as t:
            pegar = getattr(t, "get_unverified_chain", None)
            if pegar is None:
                return []
            cadeia = pegar() or []
            return [c for c in cadeia if isinstance(c, bytes)]


def _confere_com_raizes(pem, cafile):
    """openssl verify: o emissor baixado tem de fechar com uma raiz do sistema."""
    with tempfile.NamedTemporaryFile("w", suffix=".pem", delete=False) as f:
        f.write(pem)
        caminho = f.name
    try:
        cmd = ["openssl", "verify"]
        if cafile:
            cmd += ["-CAfile", cafile]
        cmd.append(caminho)
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=TIMEOUT)
        return r.returncode == 0 and r.stdout.strip().endswith(": OK")
    except (OSError, subprocess.SubprocessError):
        return False
    finally:
        os.unlink(caminho)


def _baixar_emissor(url):
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=TIMEOUT) as resp:
        dados = resp.read(AIA_MAX_BYTES + 1)
    if len(dados) > AIA_MAX_BYTES:
        raise ValueError("certificado grande demais")
    if dados.startswith(b"-----BEGIN"):
        return dados.decode("ascii")
    return ssl.DER_cert_to_PEM_cert(dados)


def completar_cadeia(url, cafile):
    """Baixa e valida o emissor que falta. Devolve True se guardou algum."""
    partes = urllib.parse.urlsplit(url)
    urls = []
    try:
        for der in _cadeia_recebida(partes.hostname, partes.port or 443):
            urls += [u for u in _urls_aia(der) if u not in urls]
    except (OSError, ssl.SSLError):
        pass
    if not urls:
        urls = list(AIA_FALLBACK)
    guardou = False
    for u in urls:
        try:
            pem = _baixar_emissor(u)
        except (OSError, ValueError, urllib.error.URLError):
            continue
        if not _confere_com_raizes(pem, cafile):
            continue
        nome = hashlib.sha256(pem.encode()).hexdigest()[:16] + ".pem"
        destino = os.path.join(_cache_dir(), nome)
        with open(destino, "w", encoding="ascii") as f:
            f.write(pem)
        guardou = True
    return guardou


def baixar(url, cafile=None):
    def tentar():
        ctx = _contexto(cafile, _emissores_em_cache())
        abridor = urllib.request.build_opener(
            urllib.request.HTTPSHandler(context=ctx),
            urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()),
        )
        req = urllib.request.Request(url, headers=CABECALHOS)
        with abridor.open(req, timeout=TIMEOUT) as resp:
            bruto = resp.read()
            charset = resp.headers.get_content_charset() or "utf-8"
        return bruto.decode(charset, "replace")

    try:
        return tentar()
    except urllib.error.URLError as e:
        if not isinstance(e.reason, ssl.SSLCertVerificationError):
            raise
    if not completar_cadeia(url, cafile):
        raise RuntimeError("certificado do portal não pôde ser validado")
    return tentar()


# ---------------------------------------------------------------- main

def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--url", default=URL)
    ap.add_argument("--cafile", default=None, help="raízes confiáveis (padrão: as do sistema)")
    ap.add_argument("--arquivo", default=None, help="lê o HTML de um arquivo em vez do portal")
    args = ap.parse_args(argv)

    # Limite total da consulta, para o painel nunca ficar esperando à toa.
    def _estourou(*_):
        raise TimeoutError("o portal não respondeu em %d s" % LIMITE_TOTAL)
    if hasattr(signal, "SIGALRM"):
        signal.signal(signal.SIGALRM, _estourou)
        signal.alarm(LIMITE_TOTAL)

    try:
        if args.arquivo:
            with open(args.arquivo, encoding="utf-8", errors="replace") as f:
                pagina = f.read()
        else:
            pagina = baixar(args.url, args.cafile)
        tabela, hora = ler_pagina(pagina)
    except Exception as e:  # o painel mostra a mensagem
        print(json.dumps({"ok": False, "erro": str(e) or e.__class__.__name__,
                          "consultadoEm": int(time.time())}, ensure_ascii=False))
        return 1

    if not tabela:
        print(json.dumps({"ok": False, "erro": "a página do portal veio sem a tabela de disponibilidade",
                          "consultadoEm": int(time.time())}, ensure_ascii=False))
        return 1

    saida = {
        "ok": True,
        "hora": hora,
        "consultadoEm": int(time.time()),
        "autorizadores": {nome: _resumo_linha(s) for nome, s in tabela.items()},
        "ufs": {uf: situacao_uf(uf, tabela) for uf in sorted(ESTADOS)},
    }
    print(json.dumps(saida, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
