#!/usr/bin/env python3
"""Consulta a disponibilidade dos webservices dos documentos fiscais eletrônicos.

Lê os painéis públicos de disponibilidade e imprime um JSON no stdout com a
situação de cada documento em cada UF:

- NF-e e CT-e: painéis nacionais (www.nfe.fazenda.gov.br e www.cte.fazenda.gov.br),
  com um semáforo por autorizador e serviço.
- NFC-e, MDF-e, BP-e, NF3-e, NFCom e NFAG: painéis da SEFAZ Virtual do RS
  (dfe-portal.svrs.rs.gov.br).
- NFS-e: não há painel; confere se o Emissor Nacional (www.nfse.gov.br) responde.
- NFC-e de AM, GO, MS, MT, PR e SP (autorizam sozinhos e não publicam painel):
  confere se o servidor de autorização aceita conexão TLS (sem enviar nada) e,
  onde a SEFAZ publica, lê o aviso da página de contingência.

Usa só a biblioteca padrão do Python, para rodar no Omarchy sem instalar nada.

TLS: o portal da NF-e manda o certificado sem a cadeia completa (o
intermediário aponta para uma raiz que não está no repositório de CAs do
sistema). Em vez de desligar a verificação, este script faz o que os
navegadores fazem: baixa o certificado emissor indicado no próprio
certificado (AIA), confere com `openssl verify` que ele é assinado por uma
raiz confiável do sistema, guarda em cache e repete a conexão com a
verificação completa.
"""

import argparse
import concurrent.futures
import hashlib
import http.cookiejar
import html.parser
import http.client
import json
import os
import re
import socket
import ssl
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

USER_AGENT = "omarchy-monitor-sefaz/1.0"
# O portal da NF-e (ASP.NET) grava um cookie e redireciona para a mesma
# página; sem guardar o cookie a resposta vira um loop de 302.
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

SVRS = "https://dfe-portal.svrs.rs.gov.br/%s/Disponibilidade"


# ------------------------------------------------- quem autoriza cada UF

def nfe_autorizador(uf):
    # Portal nacional da NF-e: autorizadores próprios, SVAN (MA) e SVRS.
    if uf in {"AM", "BA", "GO", "MG", "MS", "MT", "PE", "PR", "RS", "SP"}:
        return uf
    return "SVAN" if uf == "MA" else "SVRS"


def nfe_contingencia(uf):
    return "SVC-RS" if uf in {"AM", "BA", "GO", "MA", "MS", "MT", "PE", "PR"} else "SVC-AN"


def cte_autorizador(uf):
    # www.cte.fazenda.gov.br/portal/webServices.aspx: SVSP atende AP, PE e
    # RR; MG, MS, MT, PR, RS e SP têm ambiente próprio; o resto usa a SVRS.
    if uf in {"MG", "MS", "MT", "PR", "RS", "SP"}:
        return uf
    return "SVSP" if uf in {"AP", "PE", "RR"} else "SVRS"


def cte_contingencia(uf):
    # SVC-RS: quem autoriza na SVSP, MT, MS e SP. SVC-SP: os demais. Cada
    # SVC roda na estrutura da SEFAZ virtual do mesmo estado, que é a linha
    # do painel que indica a situação dela.
    if cte_autorizador(uf) == "SVSP" or uf in {"MT", "MS", "SP"}:
        return "SVC-RS"
    return "SVC-SP"


CTE_LINHA_CONTINGENCIA = {"SVC-RS": "SVRS", "SVC-SP": "SVSP"}

# NFC-e: dfe-portal.svrs.rs.gov.br/Nfce/Servicos lista os autorizadores. Os
# que não são RS nem SVRS não publicam painel de disponibilidade.
NFCE_PROPRIOS_SEM_PAINEL = {"AM", "GO", "MS", "MT", "PR", "SP"}

# Para esses estados dá para conferir, no mínimo, se o servidor de
# autorização da NFC-e (endereços de produção em .../Nfce/Servicos) aceita
# conexão TLS. Não se manda nenhuma requisição: só o aperto de mão.
NFCE_SERVIDORES = {
    "AM": "nfce.sefaz.am.gov.br",
    "GO": "nfe.sefaz.go.gov.br",
    "MS": "nfce.sefaz.ms.gov.br",
    "MT": "nfce.sefaz.mt.gov.br",
    "PR": "nfce.sefa.pr.gov.br",
    "SP": "nfce.fazenda.sp.gov.br",
}
# Páginas em que a própria SEFAZ publica o aviso de contingência da NFC-e.
NFCE_AVISOS = {
    "SP": "https://portal.fazenda.sp.gov.br/servicos/nfce/Paginas/Conting%C3%AAncia.aspx",
}
TIMEOUT_CONEXAO = 10
MODOS_SEM_PAINEL = ("ambos", "conexao", "aviso", "nenhum")

DOCUMENTOS = [
    {"id": "nfe", "nome": "NF-e", "descricao": "Nota Fiscal Eletrônica",
     "tipo": "tabela",
     "url": "https://www.nfe.fazenda.gov.br/portal/disponibilidade.aspx?versao=0.00&tipoConteudo=P2c98tUpxrI=",
     "portal": "https://www.nfe.fazenda.gov.br/portal/disponibilidade.aspx"},
    {"id": "nfce", "nome": "NFC-e", "descricao": "Nota Fiscal de Consumidor Eletrônica",
     "tipo": "svrs", "url": SVRS % "Nfce", "portal": SVRS % "Nfce"},
    {"id": "cte", "nome": "CT-e", "descricao": "Conhecimento de Transporte Eletrônico",
     "tipo": "tabela",
     "url": "https://www.cte.fazenda.gov.br/portal/disponibilidade.aspx?versao=1.00&tipoConteudo=PpYPDOINsU4=",
     "portal": "https://www.cte.fazenda.gov.br/portal/disponibilidade.aspx"},
    {"id": "mdfe", "nome": "MDF-e", "descricao": "Manifesto Eletrônico de Documentos Fiscais",
     "tipo": "svrs", "url": SVRS % "Mdfe", "portal": SVRS % "Mdfe"},
    {"id": "nfse", "nome": "NFS-e", "descricao": "Nota Fiscal de Serviço Eletrônica (Emissor Nacional)",
     "tipo": "acesso", "url": "https://www.nfse.gov.br/EmissorNacional",
     "portal": "https://www.nfse.gov.br/EmissorNacional"},
    {"id": "bpe", "nome": "BP-e", "descricao": "Bilhete de Passagem Eletrônico",
     "tipo": "svrs", "url": SVRS % "Bpe", "portal": SVRS % "Bpe"},
    {"id": "nf3e", "nome": "NF3-e", "descricao": "Nota Fiscal de Energia Elétrica Eletrônica",
     "tipo": "svrs", "url": SVRS % "Nf3e", "portal": SVRS % "Nf3e"},
    {"id": "nfcom", "nome": "NFCom", "descricao": "Nota Fiscal Fatura de Serviço de Comunicação Eletrônica",
     "tipo": "svrs", "url": SVRS % "Nfcom", "portal": SVRS % "Nfcom"},
    {"id": "nfag", "nome": "NFAG", "descricao": "Nota Fiscal de Água e Saneamento Eletrônica",
     "tipo": "svrs", "url": SVRS % "Nfag", "portal": SVRS % "Nfag"},
]


# ---------------------------------------------------------------- HTML

def _limpar(texto):
    return " ".join((texto or "").split())


def _estado_img(info):
    if "vermelh" in info:
        return "fora"
    if "amarel" in info:
        return "instavel"
    if "verd" in info:
        return "ok"
    return None


class _Tabela(html.parser.HTMLParser):
    """Painéis nacionais (NF-e, CT-e): linhas <tr> com células e imagens."""

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.linhas = []
        self.textos = []
        self._linha = None
        self._celula = None

    def handle_starttag(self, tag, attrs):
        if tag == "tr":
            self._linha = []
        elif tag in ("td", "th") and self._linha is not None:
            self._celula = {"tag": tag, "texto": "", "imgs": []}
            self._linha.append(self._celula)
        elif tag == "img" and self._celula is not None:
            a = dict(attrs)
            info = " ".join(a.get(k) or "" for k in ("src", "alt", "title"))
            self._celula["imgs"].append(info.lower())

    def handle_endtag(self, tag):
        if tag in ("td", "th"):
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


# Nomes do painel da NF-e quando a página vem sem cabeçalho.
SERVICOS_NFE = ["Autorização", "Retorno Autorização", "Inutilização", "Consulta Protocolo",
                "Status Serviço", "Tempo Médio", "Consulta Cadastro", "Recepção Evento"]


def _nome_coluna(texto):
    # "Autorização4" -> "Autorização"; "Recepção Sinc" fica como está.
    return re.sub(r"\s*\d+$", "", _limpar(texto))


def ler_tabela(texto_html, padrao=None):
    """Devolve ({autorizador: [serviços]}, "HH:MM")."""
    p = _Tabela()
    p.feed(texto_html)
    p.close()
    cabecalho = None
    tabela = {}
    for linha in p.linhas:
        if all(c["tag"] == "th" for c in linha) and len(linha) > 2:
            cabecalho = [_nome_coluna(c["texto"]) for c in linha[1:]]
            continue
        if len(linha) < 2:
            continue
        nome = _limpar(linha[0]["texto"])
        if not nome:
            continue
        servicos = []
        for i, celula in enumerate(linha[1:]):
            if not celula["imgs"]:
                continue
            estado = _estado_img(celula["imgs"][0])
            if estado is None:
                continue
            nomes = cabecalho or padrao or []
            nome_servico = nomes[i] if i < len(nomes) else "Serviço %d" % (i + 1)
            servicos.append({"nome": nome_servico, "estado": estado})
        if servicos:
            tabela[nome] = servicos
    texto = _limpar(" ".join(p.textos))
    achado = re.search(r"Última Verificação:\s*\d{2}/\d{2}/\d{4}\s+(\d{2}:\d{2})", texto)
    return tabela, (achado.group(1) if achado else "")


class _PainelSvrs(html.parser.HTMLParser):
    """Painéis da SVRS: grupos <h4> com linhas (ícone, <b>nome</b>, <small>msg</small>)."""

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.grupos = []        # [(titulo, [item])]
        self._em = None         # "h4", "b" ou "small"
        self._item = None

    def _grupo(self):
        if not self.grupos:
            self.grupos.append(["", []])
        return self.grupos[-1]

    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        if tag == "h4":
            self.grupos.append(["", []])
            self._em = "h4"
        elif tag == "tr":
            self._item = {"icone": "", "cor": "", "nome": "", "mensagem": ""}
        elif tag == "i" and self._item is not None and "fa-" in (a.get("class") or ""):
            self._item["icone"] = a.get("class") or ""
            self._item["cor"] = (a.get("style") or "").lower()
        elif tag in ("b", "small") and self._item is not None:
            self._em = tag

    def handle_endtag(self, tag):
        if tag in ("h4", "b", "small"):
            self._em = None
        elif tag == "tr" and self._item is not None:
            if self._item["nome"].startswith("WS"):
                self._grupo()[1].append(self._item)
            self._item = None

    def handle_data(self, data):
        if self._em == "h4":
            self._grupo()[0] += data
        elif self._em == "b" and self._item is not None:
            self._item["nome"] += data
        elif self._em == "small" and self._item is not None:
            self._item["mensagem"] += data


def _estado_svrs(item):
    icone, cor, msg = item["icone"], item["cor"], item["mensagem"].lower()
    if any(k in icone for k in ("times", "ban", "close", "remove", "minus")):
        return "fora"
    if any(k in icone for k in ("exclamation", "warning")):
        return "instavel"
    if any(k in cor for k in ("#a94442", "#d9534f", "red")):
        return "fora"
    if any(k in cor for k in ("#8a6d3b", "#f0ad4e", "orange", "yellow")):
        return "instavel"
    if "check" in icone and "normal" in msg:
        return "ok"
    return "ok" if "normal" in msg else "instavel"


# Os painéis da SVRS escrevem a maioria dos nomes sem acento.
ACENTOS = [("Autorizacao", "Autorização"), ("Situacao", "Situação"), ("Recepcao", "Recepção"),
           ("Inutilizacao", "Inutilização"), ("Manutencao", "Manutenção"),
           ("Distribuicao", "Distribuição"), ("Sincrono", "Síncrona"), ("Sincrona", "Síncrona")]


def _nome_ws(nome):
    nome = _limpar(nome)
    nome = re.sub(r"^WS\s+", "", nome)
    nome = re.sub(r"\s*\(URL\)", "", nome)
    nome = re.sub(r"\s*-\s*HMLE$", "", nome)
    nome = re.sub(r"\s+V\d+$", "", nome)
    for sem, com in ACENTOS:
        nome = re.sub(r"\b%s\b" % sem, com, nome)
    return nome


def ler_svrs(texto_html):
    """Devolve ([(grupo, [serviços])], "HH:MM" da verificação mais recente)."""
    p = _PainelSvrs()
    p.feed(texto_html)
    p.close()
    grupos, horas = [], []
    for titulo, itens in p.grupos:
        if not itens:
            continue
        servicos = []
        for item in itens:
            servicos.append({"nome": _nome_ws(item["nome"]), "estado": _estado_svrs(item),
                             "detalhe": _limpar(item["mensagem"])})
            achado = re.match(r"(\d{2}:\d{2})", _limpar(item["mensagem"]))
            if achado:
                horas.append(achado.group(1))
        grupos.append((_limpar(titulo), servicos))
    return grupos, (max(horas) if horas else "")


class _Texto(html.parser.HTMLParser):
    """Texto visível da página, um bloco por linha."""
    BLOCOS = {"p", "div", "li", "br", "tr", "td", "h1", "h2", "h3", "h4", "h5", "h6",
              "section", "article", "span", "font", "strong", "b"}
    IGNORAR = {"script", "style", "noscript", "nav", "header", "footer", "head", "select", "option"}

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.linhas, self.atual, self.ignorando = [], [], 0

    def _quebra(self):
        texto = _limpar("".join(self.atual))
        if texto:
            self.linhas.append(texto)
        self.atual = []

    def handle_starttag(self, tag, attrs):
        if tag in self.IGNORAR:
            self.ignorando += 1
        if tag in self.BLOCOS and tag not in ("span", "font", "strong", "b"):
            self._quebra()

    def handle_endtag(self, tag):
        if tag in self.IGNORAR and self.ignorando:
            self.ignorando -= 1
        if tag in self.BLOCOS and tag not in ("span", "font", "strong", "b"):
            self._quebra()

    def handle_data(self, data):
        if not self.ignorando:
            self.atual.append(data)

    def close(self):
        super().close()
        self._quebra()


AVISO_CHAVE = re.compile(r"ambiente de autoriza|apto a autorizar|conting[eê]ncia|indisponib|instabilidade", re.I)
AVISO_NORMAL = re.compile(r"\best[aá] apto a autorizar", re.I)
AVISO_PROBLEMA = re.compile(r"n[aã]o est[aá] apto|inapto|indispon[ií]vel|instabilidade|"
                            r"em conting[eê]ncia|conting[eê]ncia (est[aá] )?(ativ|autoriz|liberad)", re.I)
AVISO_MAX = 600


def _sem_email(texto):
    texto = re.sub(r"\S+@\S+", "", texto)
    texto = re.sub(r"(e-?mail|endere[cç]o)[^.;:]*indisponibilidade[^.;:]*:?", "", texto, flags=re.I)
    return _limpar(texto)


def ler_aviso(texto_html):
    """Devolve (texto do aviso, estado) ou (None, None) se não achar aviso."""
    p = _Texto()
    p.feed(texto_html)
    p.close()
    achados = []
    for linha in p.linhas:
        # Itens de menu e títulos curtos ("Contingência") não são o aviso.
        if len(linha) < 40 or not AVISO_CHAVE.search(linha):
            continue
        # A linha com o e-mail para comunicar indisponibilidade é fixa; não é aviso.
        if len(_sem_email(linha)) < 40:
            continue
        if any(linha in a for a in achados):
            continue
        achados = [a for a in achados if a not in linha] + [linha]
    if not achados:
        return None, None
    texto = " ".join(achados)
    if len(texto) > AVISO_MAX:
        texto = texto[:AVISO_MAX - 1].rstrip() + "…"
    sem_email = _sem_email(texto)
    if re.search(r"n[aã]o est[aá] apto|inapto", sem_email, re.I):
        estado = "instavel"
    elif AVISO_NORMAL.search(sem_email):
        estado = "ok"
    else:
        estado = "instavel" if AVISO_PROBLEMA.search(sem_email) else "ok"
    return texto, estado


def _socket_via_proxy(host, porta):
    proxy = os.environ.get("https_proxy") or os.environ.get("HTTPS_PROXY")
    sem = os.environ.get("no_proxy") or os.environ.get("NO_PROXY") or ""
    if not proxy or any(host.endswith(d.strip().lstrip(".")) for d in sem.split(",") if d.strip()):
        return None
    alvo = urllib.parse.urlsplit(proxy if "://" in proxy else "http://" + proxy)
    conn = http.client.HTTPConnection(alvo.hostname, alvo.port or 80, timeout=TIMEOUT_CONEXAO)
    conn.set_tunnel(host, porta)
    try:
        conn.connect()
    except OSError as e:
        conn.close()
        raise ProxyRecusou(str(e)) from e
    return conn.sock


class ProxyRecusou(Exception):
    pass


def testar_servidor(host, cafile=None, porta=443):
    """Abre TCP e faz o aperto de mão TLS com verificação ligada. Não envia dados.

    Devolve (estado, detalhe, ms): ok se o servidor respondeu ao TLS (mesmo
    que peça certificado de cliente ou use um certificado ICP-Brasil que o
    sistema não conhece), instavel se aceitou a conexão mas a derrubou, fora
    se nem aceitou a conexão. estado None quando o proxy local impediu o teste.
    """
    inicio = time.time()
    ms = lambda: int((time.time() - inicio) * 1000)
    try:
        sock = _socket_via_proxy(host, porta) or socket.create_connection((host, porta), timeout=TIMEOUT_CONEXAO)
    except ProxyRecusou as e:
        return None, "o proxy da rede não deixou testar (%s)" % str(e).split("(")[0].strip(), ms()
    except socket.gaierror:
        return "fora", "o nome %s não foi encontrado (DNS)" % host, ms()
    except (socket.timeout, TimeoutError):
        return "fora", "sem resposta em %d s" % TIMEOUT_CONEXAO, ms()
    except ConnectionRefusedError:
        return "fora", "o servidor recusou a conexão", ms()
    except OSError as e:
        return "fora", "sem conexão: %s" % (e.strerror or e), ms()
    ctx = ssl.create_default_context(cafile=cafile)
    ctx.options |= getattr(ssl, "OP_LEGACY_SERVER_CONNECT", 0)
    try:
        sock.settimeout(TIMEOUT_CONEXAO)
        with ctx.wrap_socket(sock, server_hostname=host):
            return "ok", "respondeu em %d ms" % ms(), ms()
    except ssl.SSLCertVerificationError:
        # Certificado ICP-Brasil ou cadeia incompleta: o servidor respondeu.
        return "ok", "respondeu em %d ms (certificado fora das raízes do sistema)" % ms(), ms()
    except (ssl.SSLEOFError, ssl.SSLZeroReturnError, ConnectionResetError):
        return "instavel", "aceitou a conexão mas a encerrou no TLS", ms()
    except (socket.timeout, TimeoutError):
        return "instavel", "aceitou a conexão mas não completou o TLS em %d s" % TIMEOUT_CONEXAO, ms()
    except ssl.SSLError as e:
        # Por exemplo, exige certificado digital do contribuinte: está no ar.
        motivo = str(e.reason or "")
        if "HANDSHAKE_FAILURE" in motivo or "CERTIFICATE" in motivo:
            motivo = "pede certificado digital"
        return "ok", "respondeu em %d ms%s" % (ms(), " (%s)" % motivo.lower().replace("_", " ") if motivo else ""), ms()
    except OSError as e:
        return "instavel", "conexão interrompida: %s" % (e.strerror or e), ms()
    finally:
        try:
            sock.close()
        except OSError:
            pass


def verificar_sem_painel(uf, modo, cafile, arquivos=None):
    """Situação de um estado sem painel, a partir da conexão e do aviso."""
    servicos, detalhes, extra = [], [], {}
    host = NFCE_SERVIDORES.get(uf)
    if modo in ("ambos", "conexao") and host:
        estado, detalhe, ms = testar_servidor(host, cafile)
        extra["conexao"] = {"servidor": host, "estado": estado or "desconhecido", "detalhe": detalhe, "ms": ms}
        if estado:
            servicos.append({"nome": "Servidor de autorização", "estado": estado,
                             "info": "%s · %s" % (host, detalhe),
                             "texto": {"ok": "Responde", "instavel": "Instável", "fora": "Sem resposta"}[estado]})
        detalhes.append("Servidor %s: %s." % (host, detalhe))
    url = NFCE_AVISOS.get(uf)
    if modo in ("ambos", "aviso") and url:
        extra["avisoUrl"] = url
        try:
            if arquivos:
                with open(os.path.join(arquivos, "aviso-%s.html" % uf.lower()), encoding="utf-8", errors="replace") as f:
                    pagina = f.read()
            else:
                pagina = baixar(url, cafile)
            texto, estado = ler_aviso(pagina)
        except Exception as e:
            texto, estado = None, None
            extra["avisoErro"] = "não foi possível ler o aviso: %s" % (str(e) or e.__class__.__name__)
        if texto:
            extra["aviso"] = texto
            servicos.append({"nome": "Aviso da SEFAZ-%s" % uf, "estado": estado,
                             "info": "página de contingência",
                             "texto": "Normal" if estado == "ok" else "Contingência"})
        elif "avisoErro" not in extra:
            extra["avisoErro"] = "a página de contingência não trouxe o aviso"
    if not servicos:
        resumo = "A SEFAZ-%s autoriza a própria NFC-e e não publica painel de disponibilidade." % uf
        if detalhes:
            resumo += " " + " ".join(detalhes)
        base = {"status": "cinza", "rotulo": "Sem painel", "autorizador": uf, "resumo": resumo,
                "servicos": [], "ok": 0, "total": 0}
        base.update(extra)
        return base
    base = situacao(servicos, uf)
    if base["status"] == "verde":
        base["rotulo"] = "Servidor no ar" if "conexao" in extra else "Aviso normal"
    elif base["status"] == "vermelho":
        base["rotulo"] = "Sem resposta"
    elif base["status"] == "amarelo" and any(s["estado"] == "instavel" and s["nome"].startswith("Aviso") for s in servicos):
        base["rotulo"] = "Aviso de contingência"
    partes = ["Sem painel oficial."]
    if any(x["nome"] == "Servidor de autorização" for x in servicos):
        partes.append("Testa só a conexão com o servidor, não a emissão.")
    elif detalhes:
        partes += detalhes
    if extra.get("aviso"):
        partes.append("Aviso da SEFAZ logo abaixo.")
    elif extra.get("avisoErro"):
        partes.append(extra["avisoErro"][0].upper() + extra["avisoErro"][1:] + ".")
    base["resumo"] = " ".join(partes)
    base.update(extra)
    return base


# ------------------------------------------------------------ situação

def _resumo_linha(servicos):
    if not servicos:
        return "--"
    estados = [s["estado"] for s in servicos]
    if "fora" in estados:
        return "Fora"
    if "instavel" in estados:
        return "Instável"
    return "OK"


def situacao(servicos, autorizador):
    fora = [s["nome"] for s in servicos if s["estado"] == "fora"]
    instaveis = [s["nome"] for s in servicos if s["estado"] == "instavel"]
    ok = [s["nome"] for s in servicos if s["estado"] == "ok"]
    total = len(servicos)
    if total == 0:
        status, rotulo, resumo = "cinza", "Sem dados", "O painel não trouxe o autorizador %s." % autorizador
    elif len(fora) == total:
        status, rotulo, resumo = "vermelho", "Fora do ar", "Nenhum serviço disponível."
    elif fora:
        status, rotulo = "vermelho", "Parcialmente fora"
        resumo = "%d de %d disponíveis. Fora: %s" % (total - len(fora), total, ", ".join(fora))
    elif instaveis:
        status, rotulo = "amarelo", "Instável"
        resumo = "%d de %d normais. Alerta: %s" % (len(ok), total, ", ".join(instaveis))
    else:
        status, rotulo = "verde", "Online"
        resumo = "Todos os %d serviços normais." % total if total > 1 else "Serviço normal."
    return {"status": status, "rotulo": rotulo, "resumo": resumo,
            "autorizador": autorizador, "servicos": servicos, "ok": len(ok), "total": total}


def _uf(uf, base, **extra):
    d = {"uf": uf, "nome": ESTADOS[uf]}
    d.update(base)
    d.update(extra)
    return d


def montar_tabela(doc, pagina):
    tabela, hora = ler_tabela(pagina, SERVICOS_NFE if doc["id"] == "nfe" else None)
    if not tabela:
        raise ValueError("a página veio sem a tabela de disponibilidade")
    ufs = {}
    for uf in sorted(ESTADOS):
        if doc["id"] == "nfe":
            aut, cont = nfe_autorizador(uf), nfe_contingencia(uf)
            linha_cont = cont
        else:
            aut, cont = cte_autorizador(uf), cte_contingencia(uf)
            linha_cont = CTE_LINHA_CONTINGENCIA[cont]
        ufs[uf] = _uf(uf, situacao(tabela.get(aut, []), aut), contingencia=cont,
                      contingenciaTexto=_resumo_linha(tabela.get(linha_cont, [])))
    contingencias = ({c: _resumo_linha(tabela.get(c, [])) for c in ("SVC-AN", "SVC-RS")}
                     if doc["id"] == "nfe" else
                     {c: _resumo_linha(tabela.get(l, [])) for c, l in CTE_LINHA_CONTINGENCIA.items()})
    return {"hora": hora, "ufs": ufs, "contingencias": contingencias,
            "autorizadores": {n: _resumo_linha(s) for n, s in tabela.items()}}


def montar_svrs(doc, pagina, sem_painel=None):
    grupos, hora = ler_svrs(pagina)
    if not grupos:
        raise ValueError("a página veio sem a lista de webservices")
    ufs = {}
    if doc["id"] == "nfce":
        rs = next((s for t, s in grupos if "virtual" not in t.lower()), [])
        svrs = next((s for t, s in grupos if "virtual" in t.lower()), grupos[-1][1])
        for uf in sorted(ESTADOS):
            if uf in NFCE_PROPRIOS_SEM_PAINEL:
                ufs[uf] = _uf(uf, (sem_painel or {}).get(uf) or verificar_sem_painel(uf, "nenhum", None))
            elif uf == "RS":
                ufs[uf] = _uf(uf, situacao(rs, "RS"))
            else:
                ufs[uf] = _uf(uf, situacao(svrs, "SVRS"))
    else:
        servicos = [s for _, lista in grupos for s in lista]
        base = situacao(servicos, "SVRS")
        for uf in sorted(ESTADOS):
            ufs[uf] = _uf(uf, base)
    return {"hora": hora, "ufs": ufs}


def montar_acesso(doc, pagina):
    # Sem painel público: o Emissor Nacional respondeu com uma página válida.
    servicos = [{"nome": "Emissor Nacional (portal)", "estado": "ok"}]
    base = situacao(servicos, "Sefin Nacional")
    base["resumo"] = "O Emissor Nacional respondeu. Os sistemas próprios de cada município não são verificados."
    ufs = {uf: _uf(uf, base) for uf in sorted(ESTADOS)}
    return {"hora": time.strftime("%H:%M"), "ufs": ufs}


def consultar(doc, cafile, arquivos, modo_sem_painel="nenhum"):
    inicio = time.time()
    # Estados sem painel: conexão e aviso em paralelo com o painel da SVRS.
    extras = {}
    if doc["id"] == "nfce" and modo_sem_painel != "nenhum":
        ex = concurrent.futures.ThreadPoolExecutor(max_workers=len(NFCE_PROPRIOS_SEM_PAINEL))
        extras = {uf: ex.submit(verificar_sem_painel, uf, modo_sem_painel, cafile, arquivos)
                  for uf in sorted(NFCE_PROPRIOS_SEM_PAINEL)}
        ex.shutdown(wait=False)
    try:
        if arquivos:
            caminho = os.path.join(arquivos, doc["id"] + ".html")
            with open(caminho, encoding="utf-8", errors="replace") as f:
                pagina = f.read()
        else:
            pagina = baixar(doc["url"], cafile)
        montar = {"tabela": montar_tabela, "svrs": montar_svrs, "acesso": montar_acesso}[doc["tipo"]]
        if extras:
            prazo = time.time() + TIMEOUT + TIMEOUT_CONEXAO
            sem_painel = {}
            for uf, f in extras.items():
                try:
                    sem_painel[uf] = f.result(timeout=max(0.1, prazo - time.time()))
                except Exception:
                    sem_painel[uf] = None
            dados = montar(doc, pagina, sem_painel)
        else:
            dados = montar(doc, pagina)
        dados["ok"] = True
    except Exception as e:  # um documento com problema não derruba os outros
        erro = str(e) or e.__class__.__name__
        if doc["tipo"] == "acesso" and isinstance(e, (urllib.error.URLError, OSError, TimeoutError)):
            base = situacao([{"nome": "Emissor Nacional (portal)", "estado": "fora"}], "Sefin Nacional")
            base["resumo"] = "O Emissor Nacional não respondeu: " + erro
            dados = {"ok": True, "hora": time.strftime("%H:%M"),
                     "ufs": {uf: _uf(uf, base) for uf in sorted(ESTADOS)}}
        else:
            dados = {"ok": False, "erro": erro, "ufs": {}}
    dados.update({"id": doc["id"], "nome": doc["nome"], "descricao": doc["descricao"],
                  "portal": doc["portal"], "segundos": round(time.time() - inicio, 1)})
    return dados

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
        raise RuntimeError("certificado de %s não pôde ser validado" % urllib.parse.urlsplit(url).hostname)
    return tentar()




# ---------------------------------------------------------------- main

def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--cafile", default=None, help="raízes confiáveis (padrão: as do sistema)")
    ap.add_argument("--documentos", default="",
                    help="ids separados por vírgula (padrão: todos): "
                         + ",".join(d["id"] for d in DOCUMENTOS))
    ap.add_argument("--arquivos", default=None,
                    help="pasta com <id>.html para ler em vez dos portais (testes)")
    ap.add_argument("--sem-painel", default="ambos", choices=MODOS_SEM_PAINEL,
                    help="NFC-e nos estados sem painel: testar a conexão com o servidor, "
                         "ler o aviso de contingência, ambos ou nenhum (padrão: ambos)")
    args = ap.parse_args(argv)

    pedidos = {x.strip().lower() for x in args.documentos.split(",") if x.strip()}
    docs = [d for d in DOCUMENTOS if not pedidos or d["id"] in pedidos]

    # Todos em paralelo, com prazo total: quem não responder a tempo sai como
    # erro só daquele documento, e o painel nunca fica esperando à toa.
    ex = concurrent.futures.ThreadPoolExecutor(max_workers=len(docs) or 1)
    futuros = [ex.submit(consultar, d, args.cafile, args.arquivos, args.sem_painel) for d in docs]
    concurrent.futures.wait(futuros, timeout=LIMITE_TOTAL)
    resultados = []
    for d, f in zip(docs, futuros):
        if f.done():
            resultados.append(f.result())
        else:
            resultados.append({"ok": False, "ufs": {}, "id": d["id"], "nome": d["nome"],
                               "descricao": d["descricao"], "portal": d["portal"],
                               "erro": "o portal não respondeu em %d s" % LIMITE_TOTAL})

    algum = any(r["ok"] for r in resultados)
    saida = {"ok": algum, "consultadoEm": int(time.time()), "documentos": resultados}
    if not algum:
        saida["erro"] = "; ".join("%s: %s" % (r["nome"], r.get("erro", "")) for r in resultados)
    print(json.dumps(saida, ensure_ascii=False))
    sys.stdout.flush()
    # Sai sem esperar consultas atrasadas: elas não mudam mais a resposta.
    os._exit(0 if algum else 1)


if __name__ == "__main__":
    main()
