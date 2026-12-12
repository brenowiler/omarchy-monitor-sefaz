import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

Panel {
  id: root
  moduleName: "b1n.monitor-sefaz"
  ipcTarget: "b1n.monitor-sefaz"

  property var anchorItem: null
  // A barra identifica o painel pelo widget montado no slot (BarWidget.qml).
  property var hostWidget: null
  readonly property var barIdentity: hostWidget || root

  function caminhoLocal(relativo) {
    return decodeURIComponent(String(Qt.resolvedUrl(relativo)).replace(/^file:\/\//, ""))
  }
  readonly property string helperPath: caminhoLocal("sefaz.py")

  // ---- Estados e documentos.
  readonly property var ufsValidas: ["AC", "AL", "AM", "AP", "BA", "CE", "DF", "ES", "GO", "MA", "MG", "MS", "MT", "PA", "PB", "PE", "PI", "PR", "RJ", "RN", "RO", "RR", "RS", "SC", "SE", "SP", "TO"]
  readonly property var nomes: ({
    AC: "Acre", AL: "Alagoas", AM: "Amazonas", AP: "Amapá", BA: "Bahia", CE: "Ceará",
    DF: "Distrito Federal", ES: "Espírito Santo", GO: "Goiás", MA: "Maranhão",
    MG: "Minas Gerais", MS: "Mato Grosso do Sul", MT: "Mato Grosso", PA: "Pará",
    PB: "Paraíba", PE: "Pernambuco", PI: "Piauí", PR: "Paraná", RJ: "Rio de Janeiro",
    RN: "Rio Grande do Norte", RO: "Rondônia", RR: "Roraima", RS: "Rio Grande do Sul",
    SC: "Santa Catarina", SE: "Sergipe", SP: "São Paulo", TO: "Tocantins"
  })
  readonly property var ufsPorNome: ufsValidas.slice().sort(function(a, b) { return nomes[a].localeCompare(nomes[b], "pt-BR") })
  function bandeira(uf) { return Qt.resolvedUrl("bandeiras/" + String(uf).toLowerCase() + ".png") }

  readonly property var docsValidos: ["nfe", "nfce", "cte", "mdfe", "nfse", "bpe", "nf3e", "nfcom", "nfag"]

  // ---- Configuração (shell.json, via Setup › Bar ou omarchy bar set).
  readonly property string ufPrincipal: {
    var uf = String(setting("estadoPrincipal", "SP")).trim().toUpperCase()
    return ufsValidas.indexOf(uf) >= 0 ? uf : "SP"
  }
  readonly property var acompanhados: {
    var lista = [ufPrincipal]
    var partes = String(setting("acompanhados", "")).toUpperCase().split(/[^A-Z]+/)
    for (var i = 0; i < partes.length; i++) {
      var uf = partes[i]
      if (ufsValidas.indexOf(uf) >= 0 && lista.indexOf(uf) < 0) lista.push(uf)
    }
    return lista
  }
  // Documentos monitorados, na ordem das abas. Vazio = todos.
  readonly property var documentos: {
    var lista = []
    var partes = String(setting("documentos", "")).toLowerCase().split(/[^a-z0-9]+/)
    for (var i = 0; i < partes.length; i++) {
      var id = partes[i].replace(/-/g, "")
      if (docsValidos.indexOf(id) >= 0 && lista.indexOf(id) < 0) lista.push(id)
    }
    return lista.length > 0 ? lista : docsValidos
  }
  readonly property int intervaloMinutos: {
    var n = parseInt(String(setting("intervaloMinutos", 2)), 10)
    return isFinite(n) ? Math.max(1, Math.min(60, n)) : 2
  }
  readonly property bool mostrarTodos: String(setting("mostrarTodos", true)) !== "false"
  readonly property bool notificar: String(setting("notificar", true)) !== "false"
  // NFC-e nos estados que não publicam painel (AM, GO, MS, MT, PR, SP).
  readonly property string semPainel: {
    var v = String(setting("verificacaoSemPainel", "Conexão e aviso"))
    return v === "Só conexão" ? "conexao" : (v === "Só aviso" ? "aviso" : (v === "Nenhuma" ? "nenhum" : "ambos"))
  }

  // ---- Estado.
  property var dados: null          // última resposta boa (fica visível se uma consulta falhar)
  property string erro: ""
  property bool consultando: false
  property var ultimoStatus: ({})   // "doc|UF" -> rótulo, para notificar mudanças
  property double agora: Date.now()

  readonly property var docsPorId: {
    var m = {}
    var lista = dados && dados.documentos ? dados.documentos : []
    for (var i = 0; i < lista.length; i++) m[lista[i].id] = lista[i]
    return m
  }

  // Aba aberta e UF escolhida na grade (vazio = a principal). A UF volta
  // para a principal sempre que o painel fecha; a aba fica.
  property string docEscolhido: ""
  readonly property string docAtual: documentos.indexOf(docEscolhido) >= 0 ? docEscolhido : documentos[0]
  readonly property var doc: docsPorId[docAtual] || null
  property string ufVista: ""
  readonly property string ufAtual: ufVista !== "" ? ufVista : ufPrincipal
  readonly property bool vendoOutra: ufAtual !== ufPrincipal

  function infoDe(docId, uf) {
    var d = docsPorId[docId]
    return d && d.ok && d.ufs ? (d.ufs[uf] || null) : null
  }
  readonly property var atual: infoDe(docAtual, ufAtual)
  readonly property string statusAtual: atual ? atual.status : (dados ? "cinza" : "carregando")

  // Pior situação da UF principal entre os documentos monitorados.
  function pior(a, b) {
    var ordem = ["verde", "cinza", "amarelo", "vermelho"]
    return ordem.indexOf(b) > ordem.indexOf(a) ? b : a
  }
  readonly property var problemasPrincipal: {
    var lista = []
    for (var i = 0; i < documentos.length; i++) {
      var info = infoDe(documentos[i], ufPrincipal)
      if (info && (info.status === "amarelo" || info.status === "vermelho"))
        lista.push({ doc: docsPorId[documentos[i]].nome, info: info })
    }
    return lista
  }
  readonly property string statusPrincipal: {
    if (!dados) return "carregando"
    var s = "verde"
    for (var i = 0; i < problemasPrincipal.length; i++) s = pior(s, problemasPrincipal[i].info.status)
    return s
  }

  // ---- Cores: seguem o tema do Omarchy.
  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property color dim: Qt.darker(foreground, 1.5)
  function corStatus(status, base) {
    if (status === "vermelho") return Commons.Color.urgent
    if (status === "amarelo") return Commons.Color.warning
    if (status === "verde") return base
    return Qt.darker(base, 1.6)
  }
  function marca(status) {
    if (status === "vermelho") return "󰅙"   // nf-md-close_circle
    if (status === "amarelo") return "󰀦"    // nf-md-alert
    if (status === "verde") return "󰄬"      // nf-md-check
    if (status === "carregando") return "󰔟"  // nf-md-timer_sand
    return "󰘥"                               // nf-md-help_circle_outline
  }
  // Na barra só aparece um sinal quando há problema; normal é só a bandeira.
  readonly property string alertaBarra: statusPrincipal === "vermelho" || statusPrincipal === "amarelo" ? marca(statusPrincipal) : ""
  readonly property color alertaCor: corStatus(statusPrincipal, bar ? bar.barForeground : Commons.Color.foreground)
  readonly property bool barraApagada: !dados

  readonly property string idadeTexto: {
    if (!dados || !dados.consultadoEm) return ""
    var min = Math.floor((agora / 1000 - dados.consultadoEm) / 60)
    return min < 1 ? "agora" : "há " + min + " min"
  }
  readonly property string tooltip: {
    if (!dados) return erro !== "" ? "SEFAZ: " + erro : "SEFAZ: consultando…"
    var nome = nomes[ufPrincipal]
    if (problemasPrincipal.length === 0) return "SEFAZ " + nome + ": tudo normal"
    var linhas = ["SEFAZ " + nome + ":"]
    for (var i = 0; i < problemasPrincipal.length; i++)
      linhas.push(problemasPrincipal[i].doc + " — " + problemasPrincipal[i].info.rotulo)
    return linhas.join("\n")
  }

  // ---- Ciclo do painel.
  function open() { root.controller.show() }
  function close() { root.controller.hide() }
  function toggle() { root.opened ? root.close() : root.open() }
  function switchPanel(direction) {
    if (root.bar && typeof root.bar.switchPanelFrom === "function")
      return root.bar.switchPanelFrom(root.barIdentity, direction)
    return false
  }
  onOpenedChanged: if (!opened) ufVista = ""

  function verUf(uf) { ufVista = uf === ufPrincipal ? "" : uf }
  function verDoc(id) { docEscolhido = id }
  function abrirPortal() {
    Util.execArgv(["xdg-open", doc && doc.portal ? doc.portal : "https://www.nfe.fazenda.gov.br/portal/disponibilidade.aspx"])
  }

  // Grava a UF vista como principal no shell.json; o Omarchy devolve a
  // configuração nova pelo `settings` e a barra troca de bandeira.
  function tornarPrincipal() {
    Util.execArgv(["omarchy", "bar", "set", moduleName, "estadoPrincipal", ufAtual])
    ufVista = ""
  }

  // ---- Consulta.
  property bool refazer: false
  function refresh() {
    // Pedido no meio de uma consulta (ex.: mudou a lista de documentos):
    // repete assim que ela terminar.
    if (consultando) { refazer = true; return }
    // StdioCollector.text é somente leitura: o Process zera a saída sozinho.
    consulta.command = ["python3", "-I", helperPath, "--documentos", documentos.join(","),
                        "--sem-painel", semPainel]
    consultando = true
    vigia.restart()
    consulta.running = true
  }

  // Fecha uma consulta, tenha ela terminado bem, mal ou nem começado.
  function terminar(exitCode) {
    if (!consultando) return
    consultando = false
    vigia.stop()
    var out = String(saida.text || "").trim()
    if (out === "") {
      var err = String(saidaErro.text || "").trim().split("\n").pop()
      erro = exitCode < 0 ? "não foi possível executar o python3"
                          : "o leitor terminou sem resposta" + (err !== "" ? ": " + err : "")
    } else {
      aplicar(out)
    }
    if (refazer) { refazer = false; Qt.callLater(refresh) }
  }

  function aplicar(texto) {
    var r
    try { r = JSON.parse(texto) } catch (e) { r = { ok: false, erro: "resposta inválida do leitor" } }
    if (!r || r.ok !== true || !r.documentos) {
      erro = r && r.erro ? String(r.erro) : "falha ao consultar os portais"
      return
    }
    erro = ""
    dados = r
    verificarMudancas()
  }

  function verificarMudancas() {
    var anterior = ultimoStatus
    var novo = {}
    for (var d = 0; d < documentos.length; d++) {
      var docInfo = docsPorId[documentos[d]]
      if (!docInfo || !docInfo.ok) continue
      for (var i = 0; i < acompanhados.length; i++) {
        var info = docInfo.ufs[acompanhados[i]]
        if (!info) continue
        var chave = docInfo.id + "|" + info.uf
        novo[chave] = info.rotulo
        if (notificar && anterior[chave] !== undefined && anterior[chave] !== info.rotulo)
          notificarMudanca(docInfo, info)
        // Estados sem painel: a SEFAZ trocou o texto do aviso de contingência.
        if (info.aviso) {
          novo[chave + "|aviso"] = info.aviso
          var antes = anterior[chave + "|aviso"]
          if (notificar && antes !== undefined && antes !== info.aviso)
            notificarAviso(docInfo, info)
        } else if (anterior[chave + "|aviso"] !== undefined) {
          novo[chave + "|aviso"] = anterior[chave + "|aviso"]  // falha de leitura não conta como mudança
        }
      }
    }
    ultimoStatus = novo
  }

  function notificarMudanca(docInfo, info) {
    var urgencia = info.status === "vermelho" ? "critical" : "normal"
    Util.execArgv(["omarchy-notification-send", "-g", marca(info.status), "-u", urgencia,
                   "--image", caminhoLocal("bandeiras/" + info.uf.toLowerCase() + ".png"),
                   docInfo.nome + " · " + info.nome + ": " + info.rotulo, info.resumo,
                   "--action", "Abrir portal", "xdg-open", docInfo.portal])
  }

  function notificarAviso(docInfo, info) {
    Util.execArgv(["omarchy-notification-send", "-g", "󰀦", "-u", "normal",
                   "--image", caminhoLocal("bandeiras/" + info.uf.toLowerCase() + ".png"),
                   docInfo.nome + " · SEFAZ-" + info.uf + " mudou o aviso", info.aviso,
                   "--action", "Abrir aviso", "xdg-open", info.avisoUrl || docInfo.portal])
  }

  // Mudou a lista de UFs ou de documentos: a próxima mudança vale a partir
  // do que já se sabe; documentos novos pedem uma consulta.
  onAcompanhadosChanged: if (dados) verificarMudancas()
  onDocumentosChanged: Qt.callLater(refresh)
  onSemPainelChanged: Qt.callLater(refresh)

  Process {
    id: consulta
    running: false
    stdout: StdioCollector { id: saida; waitForEnd: true }
    stderr: StdioCollector { id: saidaErro; waitForEnd: true }
    onExited: function(exitCode) { root.terminar(exitCode) }
    // Se o processo nem chegar a rodar, "exited" não vem.
    onRunningChanged: if (!running) Qt.callLater(function() { root.terminar(-1) })
  }

  // Limite de segurança: o leitor tem o próprio limite de 75 s.
  Timer {
    id: vigia
    interval: 90 * 1000
    onTriggered: {
      if (!root.consultando) return
      consulta.running = false
      root.consultando = false
      root.erro = "os portais não responderam em 90 s"
    }
  }

  Timer {
    interval: root.intervaloMinutos * 60 * 1000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  // Atualiza o "há N min" enquanto o painel está aberto.
  Timer {
    interval: 30 * 1000
    running: root.opened
    repeat: true
    triggeredOnStart: true
    onTriggered: root.agora = Date.now()
  }

  // ---- Interface.
  function rotuloCurto(info) {
    if (!info) return "—"
    if (info.rotulo === "Parcialmente fora") return "Parcial"
    if (info.rotulo === "Fora do ar" || info.rotulo === "Sem resposta") return "Fora"
    if (info.rotulo === "Servidor no ar") return "No ar"
    if (info.rotulo === "Aviso de contingência") return "Aviso"
    if (info.rotulo === "Aviso normal") return "Normal"
    return info.rotulo
  }
  function statusServico(estado) {
    return estado === "fora" ? "vermelho" : (estado === "instavel" ? "amarelo" : "verde")
  }
  function textoServico(estado) {
    return estado === "fora" ? "Fora" : (estado === "instavel" ? "Instável" : "Normal")
  }
  function statusResumo(texto) {
    return texto === "Fora" ? "vermelho" : (texto === "Instável" ? "amarelo" : (texto === "OK" ? "verde" : "cinza"))
  }
  function fundo(alpha) { return Qt.rgba(foreground.r, foreground.g, foreground.b, alpha) }

  KeyboardPanel {
    id: panel
    anchorItem: root.anchorItem
    owner: root.barIdentity
    bar: root.bar
    open: root.opened
    centerOnBar: false
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(490))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    content: PanelKeyCatcher {
      implicitHeight: coluna.implicitHeight
      anchors.fill: parent
      onCloseRequested: root.vendoOutra ? root.verUf(root.ufPrincipal) : root.close()
      onReturnRequested: root.refresh()
      onTabRequested: function(direction) { root.switchPanel(direction) }

      Flickable {
        id: rolagem
        anchors.fill: parent
        contentWidth: width
        contentHeight: coluna.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height

        Column {
          id: coluna
          width: rolagem.width
          spacing: Style.space(10)

          // Abas dos documentos, cada uma com a situação da UF vista.
          Flow {
            width: parent.width
            spacing: Style.space(4)
            Repeater {
              model: root.documentos
              delegate: Rectangle {
                id: aba
                required property var modelData
                readonly property var docInfo: root.docsPorId[modelData] || null
                readonly property var info: root.infoDe(modelData, root.ufAtual)
                readonly property string status: docInfo && !docInfo.ok ? "cinza" : (info ? info.status : "carregando")
                readonly property bool escolhida: modelData === root.docAtual
                width: rotuloAba.implicitWidth + Style.space(16)
                height: rotuloAba.implicitHeight + Style.space(8)
                color: escolhida ? root.fundo(0.16) : (toqueAba.hovered ? root.fundo(0.08) : "transparent")
                border.width: 1
                border.color: escolhida ? root.fundo(0.35) : root.fundo(0.12)

                Row {
                  id: rotuloAba
                  anchors.centerIn: parent
                  spacing: Style.space(4)
                  Text {
                    visible: aba.status === "amarelo" || aba.status === "vermelho"
                    textFormat: Text.PlainText
                    text: root.marca(aba.status)
                    color: root.corStatus(aba.status, root.foreground)
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    anchors.verticalCenter: parent.verticalCenter
                  }
                  Text {
                    textFormat: Text.PlainText
                    text: aba.docInfo ? aba.docInfo.nome : aba.modelData.toUpperCase()
                    color: aba.status === "amarelo" || aba.status === "vermelho" ? root.corStatus(aba.status, root.foreground)
                         : (aba.escolhida ? root.foreground : root.dim)
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    font.bold: aba.escolhida
                  }
                }
                HoverHandler { id: toqueAba; cursorShape: Qt.PointingHandCursor }
                TapHandler { onTapped: root.verDoc(aba.modelData) }
              }
            }
          }

          // Cabeçalho: bandeira e situação da UF vista no documento aberto.
          Item {
            width: parent.width
            height: Math.max(cabecalho.implicitHeight, bandeiraGrande.height, acoes.implicitHeight)

            Bandeira {
              id: bandeiraGrande
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
              source: root.bandeira(root.ufAtual)
              altura: Style.space(28)
              foreground: root.foreground
            }
            Column {
              id: cabecalho
              anchors.left: bandeiraGrande.right
              anchors.leftMargin: Style.space(12)
              anchors.right: acoes.left
              anchors.rightMargin: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(2)
              Row {
                width: parent.width
                spacing: Style.space(6)
                Text {
                  id: glifoTitulo
                  textFormat: Text.PlainText
                  text: root.marca(root.statusAtual)
                  color: root.corStatus(root.statusAtual, root.foreground)
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.title
                }
                Text {
                  width: parent.width - glifoTitulo.width - parent.spacing
                  textFormat: Text.PlainText
                  text: root.nomes[root.ufAtual] + (root.atual ? " · " + root.atual.rotulo : "")
                  color: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.title
                  font.bold: true
                  elide: Text.ElideRight
                }
              }
              Text {
                width: parent.width
                textFormat: Text.PlainText
                text: root.atual ? root.atual.resumo
                    : (root.doc && !root.doc.ok ? "Não foi possível ler o painel: " + root.doc.erro
                    : (root.erro !== "" ? root.erro : "Consultando os portais…"))
                color: root.doc && !root.doc.ok ? Commons.Color.warning : root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                wrapMode: Text.Wrap
              }
              Text {
                width: parent.width
                textFormat: Text.PlainText
                visible: text !== ""
                text: {
                  var partes = []
                  if (root.doc) partes.push(root.doc.descricao)
                  if (root.doc && root.doc.hora) partes.push("painel " + root.doc.hora)
                  if (root.idadeTexto !== "") partes.push("consultado " + root.idadeTexto)
                  if (root.consultando) partes.push("atualizando…")
                  return partes.join(" · ")
                }
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                wrapMode: Text.Wrap
              }
            }
            Row {
              id: acoes
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(4)
              PanelActionButton {
                visible: root.vendoOutra
                iconText: "󰓎"  // nf-md-star
                tooltipText: "Tornar estado principal"
                foreground: root.foreground
                fontFamily: root.fontFamily
                onClicked: root.tornarPrincipal()
              }
              PanelActionButton {
                visible: root.vendoOutra
                iconText: "󰁍"  // nf-md-arrow_left
                tooltipText: "Voltar ao estado principal"
                foreground: root.foreground
                fontFamily: root.fontFamily
                onClicked: root.verUf(root.ufPrincipal)
              }
              PanelActionButton {
                iconText: "󰑐"  // nf-md-refresh
                tooltipText: "Atualizar"
                foreground: root.foreground
                fontFamily: root.fontFamily
                enabled: !root.consultando
                onClicked: root.refresh()
              }
              PanelActionButton {
                iconText: "󰏌"  // nf-md-open_in_new
                tooltipText: "Abrir o painel oficial"
                foreground: root.foreground
                fontFamily: root.fontFamily
                onClicked: { root.abrirPortal(); root.close() }
              }
            }
          }

          // Erro com dados antigos ainda na tela.
          Text {
            visible: root.erro !== "" && root.dados !== null
            width: parent.width
            textFormat: Text.PlainText
            text: "Última consulta falhou: " + root.erro
            color: Commons.Color.warning
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.Wrap
          }

          PanelSeparator { width: parent.width; foreground: root.foreground; visible: root.atual !== null && root.atual.total > 0 }
          PanelSectionHeader {
            visible: root.atual !== null && root.atual.total > 0
            text: root.atual && root.doc ? "SERVIÇOS · " + root.doc.nome + " · AUTORIZADOR " + root.atual.autorizador.toUpperCase() : ""
            foreground: root.foreground
            fontFamily: root.fontFamily
          }
          Column {
            width: parent.width
            visible: root.atual !== null && root.atual.total > 0
            Repeater {
              model: root.atual ? root.atual.servicos : []
              delegate: LinhaStatus {
                required property var modelData
                readonly property string status: root.statusServico(modelData.estado)
                titulo: modelData.nome
                subtitulo: modelData.info || ""
                estado: modelData.texto || root.textoServico(modelData.estado)
                glifo: root.marca(status)
                cor: root.corStatus(status, root.foreground)
                foreground: root.foreground
                dim: root.dim
                fontFamily: root.fontFamily
              }
            }
          }

          // Estados sem painel: texto do aviso publicado pela SEFAZ.
          PanelSeparator { width: parent.width; foreground: root.foreground; visible: secaoAviso.visible }
          PanelSectionHeader {
            visible: secaoAviso.visible
            text: root.atual ? "AVISO DA SEFAZ-" + root.atual.uf : ""
            foreground: root.foreground
            fontFamily: root.fontFamily
          }
          Column {
            id: secaoAviso
            width: parent.width
            spacing: Style.space(4)
            visible: root.atual !== null && (!!root.atual.aviso || !!root.atual.avisoErro)
            Text {
              width: parent.width
              textFormat: Text.PlainText
              text: root.atual ? (root.atual.aviso || root.atual.avisoErro || "") : ""
              color: root.atual && root.atual.aviso ? root.foreground : root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.Wrap
              lineHeight: 1.15
            }
            Text {
              visible: root.atual !== null && !!root.atual.avisoUrl
              textFormat: Text.PlainText
              text: "󰏌  Abrir a página do aviso"
              color: linkAviso.hovered ? root.foreground : root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              font.underline: linkAviso.hovered
              HoverHandler { id: linkAviso; cursorShape: Qt.PointingHandCursor }
              TapHandler {
                onTapped: {
                  Util.execArgv(["xdg-open", root.atual.avisoUrl])
                  root.close()
                }
              }
            }
          }

          // UFs acompanhadas (além da principal), no documento aberto.
          PanelSeparator { width: parent.width; foreground: root.foreground; visible: root.doc !== null && root.doc.ok && root.acompanhados.length > 1 }
          PanelSectionHeader {
            visible: root.doc !== null && root.doc.ok && root.acompanhados.length > 1
            text: "ACOMPANHADOS"
            foreground: root.foreground
            fontFamily: root.fontFamily
          }
          Column {
            width: parent.width
            visible: root.doc !== null && root.doc.ok && root.acompanhados.length > 1
            Repeater {
              model: root.doc && root.doc.ok ? root.acompanhados.slice(1) : []
              delegate: LinhaStatus {
                required property var modelData
                readonly property var info: root.infoDe(root.docAtual, modelData)
                readonly property string status: info ? info.status : "cinza"
                titulo: root.nomes[modelData]
                subtitulo: info ? info.resumo : ""
                estado: info ? info.rotulo : "—"
                bandeira: root.bandeira(modelData)
                selecionada: modelData === root.ufAtual
                glifo: root.marca(status)
                cor: root.corStatus(status, root.foreground)
                foreground: root.foreground
                dim: root.dim
                fontFamily: root.fontFamily
                onClicado: root.verUf(modelData)
              }
            }
          }

          // Todos os estados no documento aberto: clique para ver os serviços.
          PanelSeparator { width: parent.width; foreground: root.foreground; visible: grade.visible }
          PanelSectionHeader {
            visible: grade.visible
            text: "TODOS OS ESTADOS · " + (root.doc ? root.doc.nome : "")
            foreground: root.foreground
            fontFamily: root.fontFamily
          }
          Grid {
            id: grade
            visible: root.mostrarTodos && root.doc !== null && root.doc.ok
            width: parent.width
            columns: 2
            columnSpacing: 0
            rowSpacing: Style.space(1)
            Repeater {
              model: grade.visible ? root.ufsPorNome : []
              delegate: Rectangle {
                id: celula
                required property var modelData
                readonly property var info: root.infoDe(root.docAtual, modelData)
                readonly property string status: info ? info.status : "cinza"
                readonly property color cor: root.corStatus(status, root.foreground)
                readonly property bool selecionada: modelData === root.ufAtual
                width: grade.width / grade.columns
                height: Math.max(nomeEstado.implicitHeight, Style.space(14)) + Style.space(8)
                color: selecionada ? root.fundo(0.14) : (toque.hovered ? root.fundo(0.07) : "transparent")

                Bandeira {
                  id: flagCelula
                  anchors.left: parent.left
                  anchors.leftMargin: Style.space(4)
                  anchors.verticalCenter: parent.verticalCenter
                  source: root.bandeira(celula.modelData)
                  altura: Style.space(14)
                  foreground: root.foreground
                }
                Text {
                  id: nomeEstado
                  anchors.left: flagCelula.right
                  anchors.leftMargin: Style.space(6)
                  anchors.right: situacaoCelula.left
                  anchors.rightMargin: Style.space(4)
                  anchors.verticalCenter: parent.verticalCenter
                  textFormat: Text.PlainText
                  text: root.nomes[celula.modelData]
                  color: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: celula.modelData === root.ufPrincipal
                  elide: Text.ElideRight
                }
                Row {
                  id: situacaoCelula
                  anchors.right: parent.right
                  anchors.rightMargin: Style.space(8)
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(4)
                  Text {
                    textFormat: Text.PlainText
                    text: root.marca(celula.status)
                    color: celula.cor
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                  }
                  Text {
                    width: Style.space(62)
                    textFormat: Text.PlainText
                    text: root.rotuloCurto(celula.info)
                    color: celula.status === "verde" ? root.dim : celula.cor
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                  }
                }
                HoverHandler { id: toque; cursorShape: Qt.PointingHandCursor }
                TapHandler { onTapped: root.verUf(celula.modelData) }
              }
            }
          }

          // Contingência: só NF-e e CT-e têm.
          PanelSeparator { width: parent.width; foreground: root.foreground; visible: contingencias.visible }
          PanelSectionHeader {
            visible: contingencias.visible
            text: "CONTINGÊNCIA · " + (root.doc ? root.doc.nome : "")
            foreground: root.foreground
            fontFamily: root.fontFamily
          }
          Column {
            id: contingencias
            width: parent.width
            visible: root.atual !== null && root.doc !== null && root.doc.contingencias !== undefined
            Repeater {
              model: root.doc && root.doc.contingencias ? Object.keys(root.doc.contingencias) : []
              delegate: LinhaStatus {
                required property var modelData
                readonly property string resumo: root.doc.contingencias[modelData] || "--"
                readonly property string status: root.statusResumo(resumo)
                titulo: modelData + (root.atual && root.atual.contingencia === modelData ? "  (contingência de " + root.nomes[root.ufAtual] + ")" : "")
                estado: resumo === "--" ? "Sem dados" : resumo
                glifo: root.marca(status)
                cor: root.corStatus(status, root.foreground)
                foreground: root.foreground
                dim: root.dim
                fontFamily: root.fontFamily
              }
            }
          }

          Text {
            width: parent.width
            textFormat: Text.PlainText
            text: root.vendoOutra ? "Esc volta ao estado principal" : "Clique num estado para ver os serviços dele"
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            horizontalAlignment: Text.AlignHCenter
          }
        }
      }
    }
  }
}
