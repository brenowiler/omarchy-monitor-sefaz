# Monitor SEFAZ para Omarchy

Plugin para a barra do [Omarchy](https://omarchy.org) 4.x que mostra a
disponibilidade dos serviços da NF-e, lida do
[portal da SEFAZ](https://www.nfe.fazenda.gov.br/portal/disponibilidade.aspx).

- **Na barra:** a bandeira do estado principal e um ícone na cor da
  situação. Normal segue o tema, amarelo indica instabilidade e vermelho
  indica serviço fora. Passe o mouse para ver o resumo.
- **Ao clicar:** abre um painel com:
  - os serviços do autorizador da sua UF (Autorização, Retorno, Inutilização,
    Protocolo, Status, Cadastro, Evento);
  - as outras UFs que você acompanha;
  - uma grade com a bandeira e a situação dos 27 estados. Clique num estado
    para ver os serviços dele; a estrela o torna o estado principal e Esc
    volta ao principal;
  - a situação das contingências SVC-AN e SVC-RS.
- **Notificações:** avisa quando a situação de uma UF acompanhada muda.
  Quando algum serviço cai, a notificação é crítica e traz um botão para
  abrir o portal.
- **Mouse:**

  | Clique | Ação |
  |---|---|
  | Esquerdo | Abre o painel |
  | Do meio | Atualiza agora |
  | Direito | Abre o portal no navegador |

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

## Configuração

Em **Setup › Bar**, nas opções do widget, ou pela linha de comando:

```bash
omarchy bar set b1n.monitor-sefaz estadoPrincipal MG
omarchy bar set b1n.monitor-sefaz acompanhados "SP, RJ, BA"
omarchy bar set b1n.monitor-sefaz intervaloMinutos 5
```

| Opção | Padrão | O que faz |
|---|---|---|
| `estadoPrincipal` | `SP` | UF mostrada na barra e no topo do painel |
| `acompanhados` | `SP` | Outras UFs no painel, separadas por vírgula |
| `intervaloMinutos` | `2` | De quanto em quanto tempo consulta o portal (1 a 60) |
| `mostrarTodos` | `true` | Mostra a grade com todos os estados no painel |
| `notificar` | `true` | Notifica quando a situação de uma UF acompanhada muda |
| `mostrarBandeira` | `true` | Mostra a bandeira do estado principal na barra |

## Como a situação é calculada

Cada UF usa um autorizador:

- **Autorizador próprio:** AM, BA, GO, MG, MS, MT, PE, PR, RS e SP.
- **SVAN:** MA.
- **SVRS:** as demais UFs.

A contingência é a SVC-RS para AM, BA, GO, MA, MS, MT, PE e PR, e a SVC-AN
para as outras.

A situação de cada UF sai dos semáforos do seu autorizador:

| Situação | Quando |
|---|---|
| Online | Todos os serviços estão verdes |
| Instável | Algum serviço está amarelo e nenhum está vermelho |
| Parcialmente fora | Algum serviço está vermelho, mas não todos |
| Fora do ar | Todos os serviços estão vermelhos |
| Sem dados | O portal não trouxe a linha do autorizador |

## Certificado do portal

O portal da SEFAZ envia o certificado sem a cadeia completa. O intermediário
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
| `BarWidget.qml` | Ícone na barra |
| `Panel.qml` | Painel, agendamento e notificações |
| `LinhaStatus.qml` | Linha do painel |
| `Bandeira.qml` | Bandeira de uma UF |
| `bandeiras/` | Bandeiras dos estados (domínio público; ver `bandeiras/CREDITOS.md`) |
| `sefaz.py` | Leitor do portal. Só usa a biblioteca padrão e imprime JSON |

Para testar o leitor sozinho:

```bash
python3 sefaz.py | python3 -m json.tool
```

## Créditos

A ideia vem do [monitor-sefaz](https://github.com/Dario-Dev-Labs/monitor-sefaz),
de Dario-Dev-Labs, um monitor de bandeja para Windows. Este plugin é uma
implementação nova, escrita para o Omarchy, e não copia código do original. O
repositório original não declara licença.
