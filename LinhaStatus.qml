import QtQuick
import qs.Commons

// Uma linha do painel: glifo colorido, bandeira opcional, título (e
// subtítulo) e o estado à direita. Com bandeira, a linha é clicável.
Rectangle {
  id: linha

  property url bandeira: ""
  property bool selecionada: false
  readonly property bool clicavel: String(bandeira) !== ""
  signal clicado()

  property string titulo: ""
  property string subtitulo: ""
  property string estado: ""
  property string glifo: ""
  property color cor: foreground
  property color foreground: "white"
  property color dim: Qt.darker(foreground, 1.5)
  property string fontFamily: Style.font.family

  width: parent ? parent.width : 0
  color: selecionada ? Qt.rgba(foreground.r, foreground.g, foreground.b, 0.14)
       : (clicavel && toque.hovered ? Qt.rgba(foreground.r, foreground.g, foreground.b, 0.07) : "transparent")

  HoverHandler { id: toque; enabled: linha.clicavel; cursorShape: Qt.PointingHandCursor }
  TapHandler { enabled: linha.clicavel; onTapped: linha.clicado() }
  implicitHeight: Math.max(textos.implicitHeight, estadoTexto.implicitHeight) + Style.space(6)

  Text {
    id: icone
    anchors.left: parent.left
    anchors.verticalCenter: parent.verticalCenter
    width: Style.space(22)
    textFormat: Text.PlainText
    text: linha.glifo
    color: linha.cor
    font.family: linha.fontFamily
    font.pixelSize: Style.font.title
  }

  Bandeira {
    id: flag
    visible: linha.clicavel
    anchors.left: icone.right
    anchors.verticalCenter: parent.verticalCenter
    source: linha.bandeira
    altura: Style.space(16)
    foreground: linha.foreground
  }

  Column {
    id: textos
    anchors.left: flag.visible ? flag.right : icone.right
    anchors.leftMargin: flag.visible ? Style.space(8) : 0
    anchors.right: estadoTexto.left
    anchors.rightMargin: Style.space(8)
    anchors.verticalCenter: parent.verticalCenter

    Text {
      width: parent.width
      textFormat: Text.PlainText
      text: linha.titulo
      color: linha.foreground
      font.family: linha.fontFamily
      font.pixelSize: Style.font.body
      elide: Text.ElideRight
    }
    Text {
      visible: linha.subtitulo !== ""
      width: parent.width
      textFormat: Text.PlainText
      text: linha.subtitulo
      color: linha.dim
      font.family: linha.fontFamily
      font.pixelSize: Style.font.caption
      elide: Text.ElideRight
    }
  }

  Text {
    id: estadoTexto
    anchors.right: parent.right
    anchors.verticalCenter: parent.verticalCenter
    textFormat: Text.PlainText
    text: linha.estado
    color: linha.cor
    font.family: linha.fontFamily
    font.pixelSize: Style.font.body
  }
}
