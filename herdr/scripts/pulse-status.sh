#!/bin/sh
# Barra do herdr (tab_bar_right): resumo do wiipo-pulse ao lado da cota do Claude, só quando a pane
# focada está dentro de ~/Documents/wiipo. Lê o estado que o pulse grava a cada checagem (não faz
# checagem nenhuma) e mostra o primeiro elo quebrado da cadeia VPN → SSO → túnel → banco.
#   ● pulse ok 42ms   tudo conectado         ◐ pulse sso expirado   conectado, mas com alerta
#   ✕ pulse vpn off   elo quebrado           ◌ pulse parado         painel fechado (ctrl+a o p abre)
# O herdr remove cores daqui, por isso os símbolos. PULSE_STATE / PULSE_CWD: só para testar.
herdr=/opt/homebrew/bin/herdr

# o herdr passa a pasta da pane ativa para os comandos da barra; pane current fica de reserva
cwd=${PULSE_CWD:-${HERDR_ACTIVE_PANE_CWD:-$("$herdr" pane current 2>/dev/null | /opt/homebrew/bin/jq -r '.result.pane | .foreground_cwd // .cwd // empty' 2>/dev/null)}}
case $cwd in
"$HOME"/Documents/wiipo | "$HOME"/Documents/wiipo/*) ;;
*) exit 0 ;;
esac

# o pulse grava em $TMPDIR/wiipo-pulse.XXXXXX/state; com mais de um aberto, vale o mais recente
tmp=${TMPDIR:-$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null || echo /tmp)}
state=${PULSE_STATE:-$(ls -t "${tmp%/}"/wiipo-pulse.*/state 2>/dev/null | head -n 1)}
val() { sed -n "s/^$1=//p" "$state" | tr -d "'" | head -n 1; }

if [ -z "$state" ] || [ ! -r "$state" ]; then
    echo "◌ pulse parado"
    exit 0
fi
last=$(val last_check)
case $last in '' | *[!0-9]*) last=0 ;; esac
if [ $(($(date +%s) - last)) -gt 60 ]; then
    echo "◌ pulse parado"
    exit 0
fi

vpn=$(val vpn_state) sso=$(val sso_state) tun=$(val tun_state) db=$(val db_state) gh=$(val gh_state) ms=$(val db_ms)
if [ "$db" = ok ]; then
    if [ "$sso" != ok ]; then echo "◐ pulse sso expirado"
    elif [ "$gh" = fail ]; then echo "◐ pulse github sem acesso"
    else echo "● pulse ok${ms:+ ${ms}ms}"
    fi
elif [ "$vpn" != ok ]; then echo "✕ pulse vpn off"
elif [ "$sso" != ok ]; then echo "✕ pulse sso expirado"
elif [ "$tun" != ok ]; then echo "✕ pulse túnel fechado"
elif [ "$db" = nopass ]; then echo "◐ pulse sem senha do banco"
elif [ -z "$db" ]; then echo "◌ pulse verificando"
else echo "✕ pulse banco sem resposta"
fi
