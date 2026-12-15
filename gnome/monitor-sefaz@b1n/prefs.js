// Preferências do Monitor SEFAZ (app Extensões › Monitor SEFAZ › engrenagem).
import Adw from 'gi://Adw';
import Gio from 'gi://Gio';
import Gtk from 'gi://Gtk';

import {ExtensionPreferences} from 'resource:///org/gnome/Shell/Extensions/js/extensions/prefs.js';

const NOMES = {
    AC: 'Acre', AL: 'Alagoas', AM: 'Amazonas', AP: 'Amapá', BA: 'Bahia', CE: 'Ceará',
    DF: 'Distrito Federal', ES: 'Espírito Santo', GO: 'Goiás', MA: 'Maranhão',
    MG: 'Minas Gerais', MS: 'Mato Grosso do Sul', MT: 'Mato Grosso', PA: 'Pará',
    PB: 'Paraíba', PE: 'Pernambuco', PI: 'Piauí', PR: 'Paraná', RJ: 'Rio de Janeiro',
    RN: 'Rio Grande do Norte', RO: 'Rondônia', RR: 'Roraima', RS: 'Rio Grande do Sul',
    SC: 'Santa Catarina', SE: 'Sergipe', SP: 'São Paulo', TO: 'Tocantins',
};
const SEM_PAINEL = [
    ['ambos', 'Conexão e aviso'], ['conexao', 'Só conexão'], ['aviso', 'Só aviso'], ['nenhum', 'Nenhuma'],
];

function comboDe(settings, chave, titulo, subtitulo, pares) {
    const row = new Adw.ComboRow({title: titulo, subtitle: subtitulo ?? '',
        model: Gtk.StringList.new(pares.map(p => p[1]))});
    const sincronizar = () => {
        const i = pares.findIndex(p => p[0] === settings.get_string(chave));
        row.selected = i >= 0 ? i : 0;
    };
    sincronizar();
    row.connect('notify::selected', () => {
        const valor = pares[row.selected]?.[0];
        if (valor && valor !== settings.get_string(chave)) settings.set_string(chave, valor);
    });
    settings.connect(`changed::${chave}`, sincronizar);
    return row;
}

function entradaDe(settings, chave, titulo) {
    const row = new Adw.EntryRow({title: titulo, show_apply_button: true});
    row.text = settings.get_string(chave);
    row.connect('apply', () => settings.set_string(chave, row.text.trim()));
    return row;
}

export default class MonitorSefazPrefs extends ExtensionPreferences {
    fillPreferencesWindow(window) {
        const s = this.getSettings();
        const page = new Adw.PreferencesPage({title: 'Monitor SEFAZ', icon_name: 'network-server-symbolic'});

        const estados = new Adw.PreferencesGroup({title: 'Estados'});
        const ufs = Object.keys(NOMES).sort((a, b) => NOMES[a].localeCompare(NOMES[b], 'pt-BR'));
        estados.add(comboDe(s, 'estado-principal', 'Estado principal',
            'Bandeira na barra e topo do painel', ufs.map(uf => [uf, `${NOMES[uf]} (${uf})`])));
        estados.add(entradaDe(s, 'acompanhados', 'UFs acompanhadas, separadas por vírgula (ex.: SP, MG, RJ)'));
        page.add(estados);

        const docs = new Adw.PreferencesGroup({title: 'Consulta',
            description: 'Documentos: nfe, nfce, cte, mdfe, nfse, bpe, nf3e, nfcom, nfag. Vazio = todos.'});
        docs.add(entradaDe(s, 'documentos', 'Documentos monitorados, separados por vírgula'));
        const intervalo = new Adw.SpinRow({title: 'Intervalo de consulta (minutos)',
            adjustment: new Gtk.Adjustment({lower: 1, upper: 60, step_increment: 1, page_increment: 5})});
        s.bind('intervalo-minutos', intervalo, 'value', Gio.SettingsBindFlags.DEFAULT);
        docs.add(intervalo);
        docs.add(comboDe(s, 'verificacao-sem-painel', 'NFC-e nos estados sem painel',
            'AM, GO, MS, MT, PR e SP', SEM_PAINEL));
        page.add(docs);

        const painel = new Adw.PreferencesGroup({title: 'Painel e avisos'});
        const notificar = new Adw.SwitchRow({title: 'Notificar quando a situação mudar',
            subtitle: 'Nas UFs acompanhadas'});
        s.bind('notificar', notificar, 'active', Gio.SettingsBindFlags.DEFAULT);
        painel.add(notificar);
        const todos = new Adw.SwitchRow({title: 'Mostrar a grade com todos os estados'});
        s.bind('mostrar-todos', todos, 'active', Gio.SettingsBindFlags.DEFAULT);
        painel.add(todos);
        page.add(painel);

        window.add(page);
    }
}
