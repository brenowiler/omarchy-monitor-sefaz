// Monitor SEFAZ para o GNOME Shell.
//
// Mesma lógica do plugin do Omarchy (Panel.qml): roda o leitor sefaz.py de
// tempos em tempos, mostra a bandeira da UF principal na barra (com alerta
// quando algum documento tem problema) e, ao clicar, um painel com abas por
// documento, serviços do autorizador, UFs acompanhadas, grade com os 27
// estados e contingências.
//
// Mouse: esquerdo abre o painel, do meio atualiza, direito abre o painel
// oficial do documento aberto.
import Clutter from 'gi://Clutter';
import GLib from 'gi://GLib';
import GObject from 'gi://GObject';
import GdkPixbuf from 'gi://GdkPixbuf';
import Gio from 'gi://Gio';
import St from 'gi://St';

import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as MessageTray from 'resource:///org/gnome/shell/ui/messageTray.js';
import * as PanelMenu from 'resource:///org/gnome/shell/ui/panelMenu.js';
import * as PopupMenu from 'resource:///org/gnome/shell/ui/popupMenu.js';
import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';

const NOMES = {
    AC: 'Acre', AL: 'Alagoas', AM: 'Amazonas', AP: 'Amapá', BA: 'Bahia', CE: 'Ceará',
    DF: 'Distrito Federal', ES: 'Espírito Santo', GO: 'Goiás', MA: 'Maranhão',
    MG: 'Minas Gerais', MS: 'Mato Grosso do Sul', MT: 'Mato Grosso', PA: 'Pará',
    PB: 'Paraíba', PE: 'Pernambuco', PI: 'Piauí', PR: 'Paraná', RJ: 'Rio de Janeiro',
    RN: 'Rio Grande do Norte', RO: 'Rondônia', RR: 'Roraima', RS: 'Rio Grande do Sul',
    SC: 'Santa Catarina', SE: 'Sergipe', SP: 'São Paulo', TO: 'Tocantins',
};
const UFS = Object.keys(NOMES).sort();
const UFS_POR_NOME = UFS.slice().sort((a, b) => NOMES[a].localeCompare(NOMES[b], 'pt-BR'));
const DOCS = ['nfe', 'nfce', 'cte', 'mdfe', 'nfse', 'bpe', 'nf3e', 'nfcom', 'nfag'];
const PORTAL_PADRAO = 'https://www.nfe.fazenda.gov.br/portal/disponibilidade.aspx';
const LIMITE_SEGUNDOS = 90;  // o leitor tem o próprio limite de 75 s
const LARGURA_UTIL = 466;  // largura interna de .sefaz-conteudo (490 px no total)

// Ícones simbólicos do tema (seguem a cor do texto via CSS).
const ICONES = {
    vermelho: 'dialog-error-symbolic',
    amarelo: 'dialog-warning-symbolic',
    verde: 'object-select-symbolic',
    carregando: 'content-loading-symbolic',
    cinza: 'dialog-question-symbolic',
};

function caixa(vertical, params = {}) {
    const b = new St.BoxLayout(params);
    if ('orientation' in b)
        b.orientation = vertical ? Clutter.Orientation.VERTICAL : Clutter.Orientation.HORIZONTAL;
    else
        b.vertical = vertical;
    return b;
}

function rotulo(text, style_class, params = {}) {
    const l = new St.Label({text: text ?? '', style_class, y_align: Clutter.ActorAlign.CENTER, ...params});
    l.clutter_text.ellipsize = 3;  // Pango.EllipsizeMode.END
    return l;
}

function quebrando(l) {
    l.clutter_text.line_wrap = true;
    l.clutter_text.ellipsize = 0;
    return l;
}

function pior(a, b) {
    const ordem = ['verde', 'cinza', 'amarelo', 'vermelho'];
    return ordem.indexOf(b) > ordem.indexOf(a) ? b : a;
}

function rotuloCurto(info) {
    if (!info) return '—';
    return {
        'Parcialmente fora': 'Parcial', 'Fora do ar': 'Fora', 'Sem resposta': 'Fora',
        'Servidor no ar': 'No ar', 'Aviso de contingência': 'Aviso', 'Aviso normal': 'Normal',
    }[info.rotulo] ?? info.rotulo;
}

const statusServico = e => (e === 'fora' ? 'vermelho' : e === 'instavel' ? 'amarelo' : 'verde');
const textoServico = e => (e === 'fora' ? 'Fora' : e === 'instavel' ? 'Instável' : 'Normal');
const statusResumo = t => (t === 'Fora' ? 'vermelho' : t === 'Instável' ? 'amarelo' : t === 'OK' ? 'verde' : 'cinza');

const Indicador = GObject.registerClass(
class Indicador extends PanelMenu.Button {
    _init(ext) {
        super._init(0.5, 'Monitor SEFAZ');
        this._ext = ext;
        this._settings = ext.getSettings();
        this._dados = null;
        this._erro = '';
        this._consultando = false;
        this._refazer = false;
        this._ultimoStatus = {};
        this._docEscolhido = '';
        this._ufVista = '';
        this._larguras = {};

        this.add_style_class_name('sefaz-botao');
        const barra = caixa(false, {style_class: 'sefaz-barra'});
        this._alerta = new St.Icon({style_class: 'sefaz-alerta', visible: false, y_align: Clutter.ActorAlign.CENTER});
        this._flagBarra = this._bandeira(this._ufPrincipal(), 14);
        barra.add_child(this._alerta);
        barra.add_child(this._flagBarra);
        this.add_child(barra);

        // Conteúdo do painel: uma área rolável dentro de um item do menu.
        this.menu.box.add_style_class_name('sefaz-menu');
        const item = new PopupMenu.PopupBaseMenuItem({reactive: false, can_focus: false, style_class: 'sefaz-item'});
        this._rolagem = new St.ScrollView({
            style_class: 'sefaz-rolagem',
            hscrollbar_policy: St.PolicyType.NEVER,
            vscrollbar_policy: St.PolicyType.AUTOMATIC,
            overlay_scrollbars: true,  // a barra não rouba largura (cortava a borda direita)
            x_expand: true,
        });
        this._conteudo = caixa(true, {style_class: 'sefaz-conteudo', x_expand: true});
        this._rolagem.child = this._conteudo;
        item.add_child(this._rolagem);
        this.menu.addMenuItem(item);
        this.menu.connect('open-state-changed', (_m, aberto) => {
            if (aberto) {
                this._ajustarAltura();
                this._desenhar();
                this._relogio = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT, 30, () => {
                    this._desenhar();
                    return GLib.SOURCE_CONTINUE;
                });
            } else {
                this._ufVista = '';
                if (this._relogio) GLib.source_remove(this._relogio);
                this._relogio = 0;
            }
        });

        this._settings.connectObject('changed', (_s, chave) => this._configMudou(chave), this);
        this._agendar();
        this._atualizarBarra();
        this._desenhar();
    }

    // ---------------------------------------------------------- mouse
    vfunc_event(event) {
        const t = event.type();
        if (t === Clutter.EventType.BUTTON_PRESS) {
            const b = event.get_button();
            if (b === Clutter.BUTTON_MIDDLE) {
                this.refresh();
                return Clutter.EVENT_STOP;
            }
            if (b === Clutter.BUTTON_SECONDARY) {
                this._abrirUrl(this._doc()?.portal ?? PORTAL_PADRAO);
                return Clutter.EVENT_STOP;
            }
        }
        return super.vfunc_event(event);
    }

    // ---------------------------------------------------- configuração
    _ufPrincipal() {
        const uf = this._settings.get_string('estado-principal').trim().toUpperCase();
        return NOMES[uf] ? uf : 'SP';
    }

    _acompanhados() {
        const lista = [this._ufPrincipal()];
        for (const uf of this._settings.get_string('acompanhados').toUpperCase().split(/[^A-Z]+/)) {
            if (NOMES[uf] && !lista.includes(uf)) lista.push(uf);
        }
        return lista;
    }

    _documentos() {
        const lista = [];
        for (const p of this._settings.get_string('documentos').toLowerCase().split(/[^a-z0-9-]+/)) {
            const id = p.replace(/-/g, '');
            if (DOCS.includes(id) && !lista.includes(id)) lista.push(id);
        }
        return lista.length ? lista : DOCS;
    }

    _configMudou(chave) {
        if (chave === 'intervalo-minutos') {
            this._agendar();
        } else if (chave === 'documentos' || chave === 'verificacao-sem-painel') {
            this.refresh();
        } else if (chave === 'estado-principal') {
            this._trocarBandeiraBarra();
        } else if (chave === 'acompanhados' && this._dados) {
            this._verificarMudancas(true);
        }
        this._atualizarBarra();
        this._desenhar();
    }

    _agendar() {
        if (this._timer) GLib.source_remove(this._timer);
        const min = Math.max(1, Math.min(60, this._settings.get_int('intervalo-minutos')));
        this._timer = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT, min * 60, () => {
            this.refresh();
            return GLib.SOURCE_CONTINUE;
        });
        if (!this._dados && !this._consultando) this.refresh();
    }

    // -------------------------------------------------------- consulta
    refresh() {
        if (this._consultando) {
            this._refazer = true;
            return;
        }
        const argv = ['python3', '-I', `${this._ext.path}/sefaz.py`,
            '--documentos', this._documentos().join(','),
            '--sem-painel', this._settings.get_string('verificacao-sem-painel')];
        let proc;
        try {
            proc = Gio.Subprocess.new(argv, Gio.SubprocessFlags.STDOUT_PIPE | Gio.SubprocessFlags.STDERR_PIPE);
        } catch (e) {
            this._erro = 'não foi possível executar o python3';
            this._atualizarBarra();
            this._desenhar();
            return;
        }
        this._proc = proc;
        this._consultando = true;
        this._cancelar = new Gio.Cancellable();
        this._vigia = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT, LIMITE_SEGUNDOS, () => {
            this._vigia = 0;
            this._erro = `os portais não responderam em ${LIMITE_SEGUNDOS} s`;
            proc.force_exit();
            return GLib.SOURCE_REMOVE;
        });
        this._desenhar();
        proc.communicate_utf8_async(null, this._cancelar, (p, res) => {
            let out = '', err = '';
            try {
                [, out, err] = p.communicate_utf8_finish(res);
            } catch (e) {
                if (e.matches?.(Gio.IOErrorEnum, Gio.IOErrorEnum.CANCELLED)) return;
                if (!this._erro) this._erro = e.message;
            }
            this._terminar(out ?? '', err ?? '');
        });
    }

    _terminar(out, err) {
        if (!this._consultando) return;
        this._consultando = false;
        this._proc = null;
        if (this._vigia) GLib.source_remove(this._vigia);
        this._vigia = 0;
        const texto = out.trim();
        if (texto === '') {
            if (!this._erro) {
                const ultima = err.trim().split('\n').pop();
                this._erro = 'o leitor terminou sem resposta' + (ultima ? `: ${ultima}` : '');
            }
        } else {
            this._aplicar(texto);
        }
        this._atualizarBarra();
        this._desenhar();
        if (this._refazer) {
            this._refazer = false;
            this.refresh();
        }
    }

    _aplicar(texto) {
        let r;
        try {
            r = JSON.parse(texto);
        } catch (e) {
            r = {ok: false, erro: 'resposta inválida do leitor'};
        }
        if (!r || r.ok !== true || !r.documentos) {
            this._erro = r?.erro ? String(r.erro) : 'falha ao consultar os portais';
            return;
        }
        this._erro = '';
        this._dados = r;
        this._verificarMudancas(false);
    }

    // ---------------------------------------------------------- dados
    _docsPorId() {
        const m = {};
        for (const d of this._dados?.documentos ?? []) m[d.id] = d;
        return m;
    }

    _docAtual() {
        const docs = this._documentos();
        return docs.includes(this._docEscolhido) ? this._docEscolhido : docs[0];
    }

    _doc() {
        return this._docsPorId()[this._docAtual()] ?? null;
    }

    _ufAtual() {
        return this._ufVista || this._ufPrincipal();
    }

    _info(docId, uf) {
        const d = this._docsPorId()[docId];
        return d?.ok && d.ufs ? d.ufs[uf] ?? null : null;
    }

    _problemasPrincipal() {
        const lista = [];
        const porId = this._docsPorId();
        for (const id of this._documentos()) {
            const info = this._info(id, this._ufPrincipal());
            if (info && (info.status === 'amarelo' || info.status === 'vermelho'))
                lista.push({doc: porId[id].nome, info});
        }
        return lista;
    }

    _statusPrincipal() {
        if (!this._dados) return 'carregando';
        return this._problemasPrincipal().reduce((s, p) => pior(s, p.info.status), 'verde');
    }

    // ----------------------------------------------------- notificações
    _verificarMudancas(silencioso) {
        const anterior = this._ultimoStatus;
        const novo = {};
        const notificar = !silencioso && this._settings.get_boolean('notificar');
        const porId = this._docsPorId();
        for (const id of this._documentos()) {
            const doc = porId[id];
            if (!doc?.ok) continue;
            for (const uf of this._acompanhados()) {
                const info = doc.ufs[uf];
                if (!info) continue;
                const chave = `${doc.id}|${uf}`;
                novo[chave] = info.rotulo;
                if (notificar && anterior[chave] !== undefined && anterior[chave] !== info.rotulo)
                    this._notificar(doc, info);
                if (info.aviso) {
                    novo[`${chave}|aviso`] = info.aviso;
                    const antes = anterior[`${chave}|aviso`];
                    if (notificar && antes !== undefined && antes !== info.aviso)
                        this._notificarAviso(doc, info);
                } else if (anterior[`${chave}|aviso`] !== undefined) {
                    novo[`${chave}|aviso`] = anterior[`${chave}|aviso`];  // falha de leitura não é mudança
                }
            }
        }
        this._ultimoStatus = novo;
    }

    _fonteNotificacoes() {
        if (!this._fonte) {
            this._fonte = new MessageTray.Source({title: 'Monitor SEFAZ', iconName: 'network-server-symbolic'});
            this._fonte.connect('destroy', () => (this._fonte = null));
            Main.messageTray.add(this._fonte);
        }
        return this._fonte;
    }

    _enviar(titulo, corpo, uf, critica, acao, url) {
        const fonte = this._fonteNotificacoes();
        const n = new MessageTray.Notification({
            source: fonte,
            title: titulo,
            body: corpo ?? '',
            gicon: Gio.FileIcon.new(Gio.File.new_for_path(this._caminhoBandeira(uf))),
        });
        n.urgency = critica ? MessageTray.Urgency.CRITICAL : MessageTray.Urgency.NORMAL;
        if (url) n.addAction(acao, () => this._abrirUrl(url));
        fonte.addNotification(n);
    }

    _notificar(doc, info) {
        this._enviar(`${doc.nome} · ${info.nome}: ${info.rotulo}`, info.resumo, info.uf,
            info.status === 'vermelho', 'Abrir portal', doc.portal);
    }

    _notificarAviso(doc, info) {
        this._enviar(`${doc.nome} · SEFAZ-${info.uf} mudou o aviso`, info.aviso, info.uf,
            false, 'Abrir aviso', info.avisoUrl || doc.portal);
    }

    _abrirUrl(url) {
        try {
            Gio.AppInfo.launch_default_for_uri(url, global.create_app_launch_context(0, -1));
        } catch (e) {
            logError(e, 'Monitor SEFAZ: não abriu o endereço');
        }
    }

    // --------------------------------------------------------- bandeiras
    _caminhoBandeira(uf) {
        return `${this._ext.path}/bandeiras/${String(uf).toLowerCase()}.png`;
    }

    // vaga: largura fixa reservada para a bandeira (as bandeiras têm
    // proporções diferentes; sem ela os nomes ao lado não se alinham).
    _bandeira(uf, altura, classe = 'sefaz-bandeira', vaga = 0) {
        const caminho = this._caminhoBandeira(uf);
        let razao = this._larguras[caminho];
        if (razao === undefined) {
            razao = 1.5;
            try {
                const [, w, h] = GdkPixbuf.Pixbuf.get_file_info(caminho);
                if (w > 0 && h > 0) razao = w / h;
            } catch (e) {}
            this._larguras[caminho] = razao;
        }
        const url = GLib.filename_to_uri(caminho, null);
        const flag = new St.Widget({
            style_class: classe,
            y_align: Clutter.ActorAlign.CENTER,
            style: `background-image: url("${url}"); background-size: cover; ` +
                   `width: ${Math.round(altura * razao)}px; height: ${altura}px;`,
        });
        if (!vaga) return flag;
        const caixaVaga = caixa(false, {style: `width: ${vaga}px;`, y_align: Clutter.ActorAlign.CENTER});
        caixaVaga.add_child(flag);
        return caixaVaga;
    }

    _trocarBandeiraBarra() {
        const pai = this._flagBarra.get_parent();
        const nova = this._bandeira(this._ufPrincipal(), 14);
        pai.replace_child(this._flagBarra, nova);
        this._flagBarra.destroy();
        this._flagBarra = nova;
    }

    // ------------------------------------------------------------ barra
    _atualizarBarra() {
        const s = this._statusPrincipal();
        const alerta = s === 'vermelho' || s === 'amarelo';
        this._alerta.visible = alerta;
        if (alerta) {
            this._alerta.icon_name = ICONES[s];
            this._alerta.style_class = `sefaz-alerta sefaz-${s}`;
        }
        this._flagBarra.opacity = this._dados ? 255 : 115;
        const nome = NOMES[this._ufPrincipal()];
        const problemas = this._problemasPrincipal();
        this.accessible_name = !this._dados ? 'SEFAZ: consultando'
            : problemas.length === 0 ? `SEFAZ ${nome}: tudo normal`
                : `SEFAZ ${nome}: ` + problemas.map(p => `${p.doc} ${p.info.rotulo}`).join(', ');
    }

    _ajustarAltura() {
        const monitor = Main.layoutManager.primaryMonitor;
        if (monitor)
            this._rolagem.style = `max-height: ${Math.round(monitor.height * 0.85 - Main.panel.height - 40)}px;`;
    }

    // ----------------------------------------------------------- painel
    _icone(status, classe = 'sefaz-glifo') {
        return new St.Icon({
            icon_name: ICONES[status] ?? ICONES.cinza,
            style_class: `${classe} sefaz-${status}`,
            y_align: Clutter.ActorAlign.CENTER,
        });
    }

    _botaoAcao(icone, dica, acao, sensivel = true) {
        const b = new St.Button({
            style_class: 'sefaz-acao',
            child: new St.Icon({icon_name: icone, style_class: 'sefaz-acao-icone'}),
            accessible_name: dica,
            can_focus: true,
            reactive: sensivel,
        });
        b.connect('clicked', acao);
        return b;
    }

    // Seção: linha divisória + título juntos; devolve a lista (sem folga
    // entre as linhas) onde a seção põe o conteúdo dela.
    _cabecalhoSecao(texto) {
        const secao = caixa(true, {style_class: 'sefaz-secao-caixa', x_expand: true});
        secao.add_child(new St.Widget({style_class: 'sefaz-separador', x_expand: true}));
        secao.add_child(rotulo(texto, 'sefaz-secao'));
        this._conteudo.add_child(secao);
        const lista = caixa(true, {style_class: 'sefaz-lista', x_expand: true});
        this._conteudo.add_child(lista);
        return lista;
    }

    _linha({status, titulo, subtitulo, estado, uf, selecionada, aoClicar}) {
        const l = caixa(false, {style_class: 'sefaz-linha', x_expand: true});
        if (selecionada) l.add_style_class_name('selecionada');
        l.add_child(this._icone(status));
        if (uf) l.add_child(this._bandeira(uf, 16, 'sefaz-bandeira', 26));
        const textos = caixa(true, {x_expand: true, y_align: Clutter.ActorAlign.CENTER});
        textos.add_child(rotulo(titulo, 'sefaz-linha-titulo'));
        if (subtitulo) textos.add_child(rotulo(subtitulo, 'sefaz-linha-sub'));
        l.add_child(textos);
        l.add_child(rotulo(estado, `sefaz-linha-estado sefaz-${status}`));
        if (!aoClicar) return l;
        const b = new St.Button({style_class: 'sefaz-clicavel', child: l, x_expand: true, can_focus: true});
        b.connect('clicked', aoClicar);
        return b;
    }

    _verUf(uf) {
        this._ufVista = uf === this._ufPrincipal() ? '' : uf;
        this._desenhar();
    }

    _desenhar() {
        if (!this._conteudo || !this.menu.isOpen && this._conteudo.get_n_children() > 0)
            return;  // fechado: desenha na próxima abertura
        this._conteudo.destroy_all_children();
        const c = this._conteudo;
        const porId = this._docsPorId();
        const docAtual = this._docAtual();
        const doc = porId[docAtual] ?? null;
        const ufAtual = this._ufAtual();
        const ufPrincipal = this._ufPrincipal();
        const vendoOutra = ufAtual !== ufPrincipal;
        const atual = this._info(docAtual, ufAtual);
        const statusAtual = atual ? atual.status : this._dados ? 'cinza' : 'carregando';

        // Abas dos documentos, com a situação da UF vista (até 5 por fila).
        const abas = caixa(true, {style_class: 'sefaz-abas'});
        let fila = null;
        for (const [n, id] of this._documentos().entries()) {
            if (n % 5 === 0) {
                fila = caixa(false, {style_class: 'sefaz-abas-fila'});
                abas.add_child(fila);
            }
            const d = porId[id];
            const info = this._info(id, ufAtual);
            const status = d && !d.ok ? 'cinza' : info ? info.status : 'carregando';
            const problema = status === 'amarelo' || status === 'vermelho';
            const conteudo = caixa(false, {style: 'spacing: 4px;'});
            if (problema) conteudo.add_child(this._icone(status, 'sefaz-glifo-aba'));
            conteudo.add_child(rotulo(d ? d.nome : id.toUpperCase(), problema ? `sefaz-${status}` : ''));
            const aba = new St.Button({style_class: 'sefaz-aba', child: conteudo, can_focus: true});
            if (id === docAtual) aba.add_style_class_name('escolhida');
            aba.connect('clicked', () => {
                this._docEscolhido = id;
                this._desenhar();
            });
            fila.add_child(aba);
        }
        c.add_child(abas);

        // Cabeçalho: bandeira e situação da UF vista no documento aberto.
        const cab = caixa(false, {style_class: 'sefaz-cabecalho', x_expand: true});
        cab.add_child(this._bandeira(ufAtual, 28, 'sefaz-bandeira-grande'));
        const textos = caixa(true, {y_align: Clutter.ActorAlign.CENTER, style: 'spacing: 2px;'});
        const titulo = caixa(false, {style: 'spacing: 6px;'});
        titulo.add_child(this._icone(statusAtual, 'sefaz-glifo-titulo'));
        titulo.add_child(rotulo(NOMES[ufAtual] + (atual ? ` · ${atual.rotulo}` : ''), 'sefaz-titulo'));
        textos.add_child(titulo);
        const resumo = atual ? atual.resumo
            : doc && !doc.ok ? `Não foi possível ler o painel: ${doc.erro}`
                : this._erro || 'Consultando os portais…';
        textos.add_child(quebrando(rotulo(resumo, doc && !doc.ok ? 'sefaz-resumo sefaz-amarelo' : 'sefaz-resumo')));
        const partes = [];
        if (doc) partes.push(doc.descricao);
        if (doc?.hora) partes.push(`painel ${doc.hora}`);
        if (this._dados?.consultadoEm) {
            const min = Math.floor((Date.now() / 1000 - this._dados.consultadoEm) / 60);
            partes.push(`consultado ${min < 1 ? 'agora' : `há ${min} min`}`);
        }
        if (this._consultando) partes.push('atualizando…');
        if (partes.length) textos.add_child(quebrando(rotulo(partes.join(' · '), 'sefaz-legenda')));
        cab.add_child(textos);
        const acoes = caixa(false, {style_class: 'sefaz-acoes', y_align: Clutter.ActorAlign.CENTER});
        if (vendoOutra) {
            acoes.add_child(this._botaoAcao('starred-symbolic', 'Tornar estado principal', () => {
                this._settings.set_string('estado-principal', ufAtual);
                this._ufVista = '';
            }));
            acoes.add_child(this._botaoAcao('go-previous-symbolic', 'Voltar ao estado principal',
                () => this._verUf(ufPrincipal)));
        }
        acoes.add_child(this._botaoAcao('view-refresh-symbolic', 'Atualizar', () => this.refresh(), !this._consultando));
        acoes.add_child(this._botaoAcao('web-browser-symbolic', 'Abrir o painel oficial', () => {
            this._abrirUrl(doc?.portal ?? PORTAL_PADRAO);
            this.menu.close();
        }));
        cab.add_child(acoes);
        // Largura fixa para o texto quebrar na medida certa: numa caixa
        // horizontal o GNOME mede a altura pela largura natural (sem quebra).
        const nAcoes = acoes.get_n_children();
        textos.style = `spacing: 2px; width: ${LARGURA_UTIL - 46 - 2 * 8 - (nAcoes * 28 + (nAcoes - 1) * 4)}px;`;
        c.add_child(cab);

        if (this._erro && this._dados)
            c.add_child(quebrando(rotulo(`Última consulta falhou: ${this._erro}`, 'sefaz-legenda sefaz-amarelo')));

        // Serviços do autorizador.
        if (atual && atual.total > 0) {
            const lista = this._cabecalhoSecao(`SERVIÇOS · ${doc.nome} · AUTORIZADOR ${String(atual.autorizador).toUpperCase()}`);
            for (const s of atual.servicos) {
                const st = statusServico(s.estado);
                lista.add_child(this._linha({status: st, titulo: s.nome, subtitulo: s.info || '',
                    estado: s.texto || textoServico(s.estado)}));
            }
        }

        // Estados sem painel: aviso publicado pela SEFAZ.
        if (atual && (atual.aviso || atual.avisoErro)) {
            const lista = this._cabecalhoSecao(`AVISO DA SEFAZ-${atual.uf}`);
            lista.add_child(quebrando(rotulo(atual.aviso || atual.avisoErro,
                atual.aviso ? 'sefaz-aviso' : 'sefaz-legenda')));
            if (atual.avisoUrl) {
                const link = new St.Button({style_class: 'sefaz-link', label: 'Abrir a página do aviso',
                    x_align: Clutter.ActorAlign.START, can_focus: true});
                link.connect('clicked', () => {
                    this._abrirUrl(atual.avisoUrl);
                    this.menu.close();
                });
                lista.add_child(link);
            }
        }

        // UFs acompanhadas além da principal.
        const acompanhados = this._acompanhados();
        if (doc?.ok && acompanhados.length > 1) {
            const lista = this._cabecalhoSecao('ACOMPANHADOS');
            for (const uf of acompanhados.slice(1)) {
                const info = this._info(docAtual, uf);
                lista.add_child(this._linha({status: info ? info.status : 'cinza', titulo: NOMES[uf],
                    subtitulo: info ? info.resumo : '', estado: info ? info.rotulo : '—', uf,
                    selecionada: uf === ufAtual, aoClicar: () => this._verUf(uf)}));
            }
        }

        // Grade com os 27 estados.
        if (this._settings.get_boolean('mostrar-todos') && doc?.ok) {
            const lista = this._cabecalhoSecao(`TODOS OS ESTADOS · ${doc.nome}`);
            const grade = caixa(true, {style_class: 'sefaz-grade', x_expand: true});
            for (let i = 0; i < UFS_POR_NOME.length; i += 2) {
                const fila = caixa(false);
                for (const uf of UFS_POR_NOME.slice(i, i + 2))
                    fila.add_child(this._celula(uf, docAtual, ufAtual, ufPrincipal));

                grade.add_child(fila);
            }
            lista.add_child(grade);
        }

        // Contingências (NF-e e CT-e).
        if (atual && doc?.contingencias) {
            const lista = this._cabecalhoSecao(`CONTINGÊNCIA · ${doc.nome}`);
            for (const nome of Object.keys(doc.contingencias)) {
                const r = doc.contingencias[nome] || '--';
                lista.add_child(this._linha({status: statusResumo(r),
                    titulo: nome + (atual.contingencia === nome ? `  (contingência de ${NOMES[ufAtual]})` : ''),
                    estado: r === '--' ? 'Sem dados' : r}));
            }
        }

        c.add_child(rotulo(vendoOutra ? 'A seta volta ao estado principal'
            : 'Clique num estado para ver os serviços dele', 'sefaz-rodape', {x_align: Clutter.ActorAlign.CENTER}));
    }

    _celula(uf, docAtual, ufAtual, ufPrincipal) {
        const info = this._info(docAtual, uf);
        const status = info ? info.status : 'cinza';
        const l = caixa(false, {style_class: 'sefaz-celula', x_expand: true});
        l.add_child(this._bandeira(uf, 14, 'sefaz-bandeira', 23));
        l.add_child(rotulo(NOMES[uf], uf === ufPrincipal ? 'sefaz-celula-nome principal' : 'sefaz-celula-nome',
            {x_expand: true}));
        l.add_child(this._icone(status, 'sefaz-glifo-celula'));
        l.add_child(rotulo(rotuloCurto(info), status === 'verde' ? 'sefaz-celula-estado'
            : `sefaz-celula-estado sefaz-${status}`));
        // Duas colunas de largura fixa: nomes, ícones e situações alinhados.
        const b = new St.Button({style_class: 'sefaz-clicavel', child: l, can_focus: true,
            style: `width: ${Math.floor(LARGURA_UTIL / 2)}px;`});
        if (uf === ufAtual) b.add_style_class_name('selecionada');
        b.connect('clicked', () => this._verUf(uf));
        return b;
    }

    destroy() {
        if (this._timer) GLib.source_remove(this._timer);
        if (this._vigia) GLib.source_remove(this._vigia);
        if (this._relogio) GLib.source_remove(this._relogio);
        this._timer = this._vigia = this._relogio = 0;
        this._cancelar?.cancel();
        this._proc?.force_exit();
        this._settings.disconnectObject(this);
        this._fonte?.destroy();
        super.destroy();
    }
});

export default class MonitorSefaz extends Extension {
    enable() {
        this._indicador = new Indicador(this);
        Main.panel.addToStatusArea(this.uuid, this._indicador, 0, 'right');
    }

    disable() {
        this._indicador?.destroy();
        this._indicador = null;
    }
}
