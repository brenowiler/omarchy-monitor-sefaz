# Monitor SEFAZ para Omarchy e GNOME

Plugin para a barra do [Omarchy](https://omarchy.org) 4.x e extensão para o
[GNOME Shell](#gnome) (46 a 49) que mostram a disponibilidade dos webservices dos documentos fiscais eletrônicos, por
estado, lida dos painéis oficiais.

| Documento | Fonte |
|---|---|
| NF-e | [Portal Nacional da NF-e](https://www.nfe.fazenda.gov.br/portal/disponibilidade.aspx), por autorizador |
| CT-e | [Portal Nacional do CT-e](https://www.cte.fazenda.gov.br/portal/disponibilidade.aspx), por autorizador |
| NFC-e | [Painel da SVRS](https://dfe-portal.svrs.rs.gov.br/Nfce/Disponibilidade) (RS e estados atendidos pela SVRS). AM, GO, MS, MT, PR e SP não têm painel: conexão com o servidor de autorização e aviso de contingência (SP) |
| MDF-e, BP-e, NF3-e, NFCom, NFAG | Painéis da [SEFAZ Virtual do RS](https://dfe-portal.svrs.rs.gov.br/) |
| NFS-e | Sem painel público: confere se o [Emissor Nacional](https://www.nfse.gov.br/EmissorNacional) responde |

- **Na barra:** só a bandeira do estado principal. Quando algum documento
  desse estado está instável ou fora, aparece um alerta amarelo ou vermelho
  ao lado. Passe o mouse para ver quais documentos têm problema.
- **Ao clicar:** abre um painel com:
  - uma aba por documento. A aba fica em amarelo ou vermelho quando aquele
    documento tem problema no estado que você está vendo;
  - os serviços do autorizador do estado no documento aberto;
  - as outras UFs que você acompanha;
  - uma grade com a bandeira, o nome e a situação dos 27 estados. Clique
    num estado para ver os serviços dele. A estrela o torna o estado
    principal; a seta ou Esc voltam ao principal;
  - a situação das contingências (NF-e: SVC-AN e SVC-RS; CT-e: SVC-RS e
    SVC-SP).
- **Notificações:** avisam quando a situação de um documento muda numa UF
  acompanhada. Quando algum serviço cai, a notificação é crítica, leva a
  bandeira do estado e tem um botão para abrir o painel oficial.
- **Mouse:**

  | Clique | Ação |
  |---|---|
  | Esquerdo | Abre o painel |
  | Do meio | Atualiza agora |
  | Direito | Abre o painel oficial do documento aberto |

## Instalação

```bash
omarchy plugin add https://github.com/brenowiler/omarchy-monitor-sefaz.git --enable
```

O widget entra no lado direito da barra. Para mudar de lugar, arraste ou use
`omarchy bar move b1n.monitor-sefaz --section left`.

Para atualizar: `omarchy plugin update b1n.monitor-sefaz --yes` e depois
`omarchy-restart-shell` para o painel carregar o código novo.
Para remover: `omarchy plugin remove b1n.monitor-sefaz`.

Requisitos: `python3` e `openssl`. Os dois já vêm no Omarchy, e o plugin não
precisa de pacote extra.

## GNOME

Extensão do GNOME Shell 46 a 49 (Debian 13, Ubuntu 24.04 e mais novos), com
o mesmo leitor e o mesmo painel: bandeira na barra, abas por documento,
serviços, acompanhados, grade com os 27 estados, contingências e
notificações com botão para o portal. Os cliques são os mesmos da tabela
acima.

```bash
git clone https://github.com/brenowiler/omarchy-monitor-sefaz.git ~/monitor-sefaz
```

```bash
~/monitor-sefaz/gnome/install.sh
```

No Wayland o GNOME só carrega uma extensão nova no login: depois da primeira
instalação, saia e entre de novo. A bandeira aparece no lado direito da barra.

Para atualizar:

```bash
cd ~/monitor-sefaz && git pull && gnome/install.sh
```

Para remover: `~/monitor-sefaz/gnome/install.sh --remove`.

As opções ficam no app **Extensões** (engrenagem do Monitor SEFAZ) ou em
`gnome-extensions prefs monitor-sefaz@b1n`. São as mesmas da
[tabela de configuração](#configuração); pela linha de comando:

```bash
gsettings --schemadir ~/.local/share/gnome-shell/extensions/monitor-sefaz@b1n/schemas \
  set org.gnome.shell.extensions.monitor-sefaz acompanhados "SP, RJ, BA"
```

| Omarchy | GNOME (gsettings) |
|---|---|
| `estadoPrincipal` | `estado-principal` |
| `acompanhados` | `acompanhados` |
| `documentos` | `documentos` |
| `intervaloMinutos` | `intervalo-minutos` |
| `mostrarTodos` | `mostrar-todos` |
| `notificar` | `notificar` |
| `verificacaoSemPainel` | `verificacao-sem-painel`: `ambos`, `conexao`, `aviso` ou `nenhum` |

Requisitos: `python3` e `openssl`, que já vêm no Debian e no Ubuntu.

## Configuração

Em **Setup › Bar**, nas opções do widget, ou pela linha de comando:

```bash
omarchy bar set b1n.monitor-sefaz estadoPrincipal MG
omarchy bar set b1n.monitor-sefaz acompanhados "SP, RJ, BA"
omarchy bar set b1n.monitor-sefaz documentos "nfe, nfce, cte, mdfe"
omarchy bar set b1n.monitor-sefaz intervaloMinutos 5
```

| Opção | Padrão | O que faz |
|---|---|---|
| `estadoPrincipal` | `SP` | Estado da bandeira na barra e do topo do painel |
| `acompanhados` | `SP` | Outras UFs no painel, separadas por vírgula |
| `documentos` | todos | Documentos monitorados, na ordem das abas: `nfe`, `nfce`, `cte`, `mdfe`, `nfse`, `bpe`, `nf3e`, `nfcom`, `nfag` |
| `intervaloMinutos` | `2` | De quanto em quanto tempo consulta os painéis (1 a 60) |
| `mostrarTodos` | `true` | Mostra a grade com todos os estados no painel |
| `notificar` | `true` | Notifica quando a situação muda numa UF acompanhada |
| `verificacaoSemPainel` | `Conexão e aviso` | NFC-e nos estados sem painel: `Conexão e aviso`, `Só conexão`, `Só aviso` ou `Nenhuma` |

## Quem autoriza cada estado

**NF-e:**
- Autorizador próprio: AM, BA, GO, MG, MS, MT, PE, PR, RS e SP.
- SVAN: MA.
- SVRS: os demais.
- Contingência: SVC-RS para AM, BA, GO, MA, MS, MT, PE e PR; SVC-AN para os
  outros.

**CT-e** (conforme a
[relação de webservices](https://www.cte.fazenda.gov.br/portal/webServices.aspx)):
- Autorizador próprio: MG, MS, MT, PR, RS e SP.
- SVSP: AP, PE e RR.
- SVRS: os demais.
- Contingência: SVC-RS para quem usa a SVSP, MT, MS e SP; SVC-SP para os
  outros. O painel nacional não tem linha própria para as SVC; a situação
  delas é a da SEFAZ virtual que as hospeda (SVRS e SVSP).

**NFC-e:**
- AM, GO, MS, MT, PR e SP autorizam a própria NFC-e e não publicam painel.
  Para eles o plugin faz duas verificações (opção `verificacaoSemPainel`):
  - **Conexão:** abre uma conexão TLS com o servidor de autorização de
    produção (endereços da [lista de webservices da SVRS](https://dfe-portal.svrs.rs.gov.br/Nfce/Servicos))
    e encerra logo depois do aperto de mão, sem enviar nada. Se o servidor
    responde, mesmo pedindo certificado digital, aparece "Servidor no ar".
    Se não responde, "Sem resposta". Isso mostra que o servidor está de pé,
    não que a emissão está funcionando.
  - **Aviso:** lê o aviso da [página de contingência da SEFAZ-SP](https://portal.fazenda.sp.gov.br/servicos/nfce/Paginas/Conting%C3%AAncia.aspx),
    mostra o texto no painel e notifica quando ele muda. Se o aviso disser
    que o ambiente não está apto ou que há contingência, aparece "Aviso de
    contingência". Os outros estados não têm uma página equivalente.
  - Com `Nenhuma`, ou se nada puder ser verificado, aparecem como "Sem painel".
- RS usa o painel "SEFAZ-RS" da SVRS; os demais, o da "SEFAZ Virtual do RS".

**MDF-e, BP-e, NF3-e, NFCom e NFAG:** o painel da SVRS vale para todos os
estados.

**NFS-e:** não existe painel público. O plugin confere só se o Emissor
Nacional responde; os sistemas próprios de cada município não são
verificados.

## Como a situação é calculada

| Situação | Quando |
|---|---|
| Online | Todos os serviços estão normais |
| Instável | Algum serviço está em alerta e nenhum está fora |
| Parcialmente fora | Algum serviço está fora, mas não todos |
| Fora do ar | Todos os serviços estão fora |
| Sem dados | O painel não trouxe o autorizador |
| Servidor no ar | Estado sem painel cujo servidor de autorização respondeu |
| Sem resposta | Estado sem painel cujo servidor não aceitou conexão |
| Aviso de contingência | A SEFAZ publicou aviso de contingência ou de indisponibilidade |
| Sem painel | O estado não publica painel para esse documento |

Se um painel não puder ser lido, só aquele documento mostra o erro; os
outros continuam funcionando.

## Certificados

O portal da NF-e envia o certificado sem a cadeia completa. O intermediário
aponta para uma raiz da Let's Encrypt que não está no repositório de CAs do
sistema. Por isso muitos scripts desligam a verificação de TLS. **Este plugin
não desliga.** Ele faz o mesmo que os navegadores:

1. Baixa o certificado emissor que falta, no endereço indicado dentro do
   próprio certificado (AIA).
2. Confere com `openssl verify` que esse emissor é assinado por uma raiz
   confiável do sistema. Um certificado falso é recusado.
3. Guarda o emissor em `~/.cache/omarchy-monitor-sefaz/` e repete a conexão
   com a verificação completa, incluindo o nome do servidor.

## Arquivos

| Arquivo | Função |
|---|---|
| `manifest.json` | Manifest do plugin (id `b1n.monitor-sefaz`, tipo `bar-widget`) |
| `BarWidget.qml` | Bandeira e alerta na barra |
| `Panel.qml` | Painel, agendamento e notificações |
| `LinhaStatus.qml` | Linha do painel |
| `Bandeira.qml` | Bandeira de uma UF |
| `bandeiras/` | Bandeiras dos estados (domínio público; ver `bandeiras/CREDITOS.md`) |
| `sefaz.py` | Leitor dos painéis. Só usa a biblioteca padrão e imprime JSON |
| `gnome/monitor-sefaz@b1n/` | Extensão do GNOME Shell (barra, painel, notificações e preferências) |
| `gnome/install.sh` | Instala, atualiza ou remove a extensão do GNOME |

Para testar o leitor sozinho:

```bash
python3 sefaz.py | python3 -m json.tool | less
```

Só alguns documentos: `python3 sefaz.py --documentos nfe,cte`.

## Créditos

A ideia vem do [monitor-sefaz](https://github.com/Dario-Dev-Labs/monitor-sefaz),
de Dario-Dev-Labs, um monitor de bandeja para Windows. Este plugin é uma
implementação nova, escrita para o Omarchy e o GNOME, e não copia código do original. O
repositório original não declara licença.
