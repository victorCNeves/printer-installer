#!/usr/bin/env bash

set -o pipefail

DOMINIO="cp.utfpr.edu.br"
SERVIDOR_IMPRESSORA="impressoras.cp.utfpr.edu.br"

IMPRESSORAS=(
    "AMBULATORIO" "CIPECA" "CIPEMA" "COGERH" "DEMAP" "DEPRO"
    "DERAC" "DIREC" "DIRPPG" "FISICA" "G106" "GADIR"
    "GHI_01" "INCUBADORA" "K" "LINGUAS" "PROFMAT"
    "QUADRA" "QUIMICA" "S323_01" "S323_02" "SECCOORD" "SEGEA" "SUBSOLO_A"
)

TIPO_PACOTE=""
DRIVER_NOME=""
URL_DRIVER=""
GERENCIADOR_RPM=""
PPD_ARQUIVO=""
USUARIO=""
SENHA=""
LOCAL_ESCOLHIDO=""
APENAS_ADICIONAR=false
DRIVER_GENERICO=false

mostrar_ajuda() {
    cat <<EOF
Uso: sudo bash $0 [opções]

Opções:
  -h    Exibe esta ajuda e sai
  -a    Apenas adiciona a impressora
  -g    Adiciona a impressora com driver genérico
EOF
}

exigir_root() {
    if [[ "$EUID" -ne 0 ]]; then
        echo "Por favor, execute este script com sudo: sudo bash $0"
        exit 1
    fi
}

localizar_ppd() {
    find /usr/share/ppd /usr/share/cups/model \
        \( -type f -o -type l \) \
        -iname "*dcpl5512dn*.ppd" -print -quit 2>/dev/null
}

localizar_backend_smb() {
    local diretorio

    for diretorio in \
        /usr/lib/cups/backend \
        /usr/libexec/cups/backend \
        /usr/lib64/cups/backend
    do
        if [[ -x "$diretorio/smb" ]]; then
            echo "$diretorio/smb"
            return 0
        fi
    done

    return 1
}

detectar_ambiente() {
    if command -v apt-get >/dev/null 2>&1; then
        TIPO_PACOTE="deb"
        DRIVER_NOME="dcpl5512.deb"
        URL_DRIVER="https://download.brother.com/welcome/dlf105822/dcpl5512dnpdrv-4.0.3-2.i386.deb"
    elif command -v dnf >/dev/null 2>&1 || command -v yum >/dev/null 2>&1; then
        TIPO_PACOTE="rpm"
        DRIVER_NOME="dcpl5512.rpm"
        URL_DRIVER="https://download.brother.com/welcome/dlf105847/dcpl5512dnpdrv-4.0.3-3.i386.rpm"
        if command -v dnf >/dev/null 2>&1; then
            GERENCIADOR_RPM="dnf"
        else
            GERENCIADOR_RPM="yum"
        fi
    else
        TIPO_PACOTE="manual"
    fi
}

validar_prerequisitos_smb() {
    local backend_smb

    if ! command -v lpadmin >/dev/null 2>&1; then
        echo "ERRO: CUPS não está instalado."
        return 1
    fi

    if ! systemctl enable --now cups; then
        echo "ERRO: não foi possível ativar o serviço CUPS."
        return 1
    fi

    if ! command -v smbclient >/dev/null 2>&1; then
        echo "ERRO: smbclient não está instalado."
        return 1
    fi

    backend_smb=$(localizar_backend_smb)
    if [[ -z "$backend_smb" ]]; then
        echo "ERRO: backend SMB do CUPS não encontrado."
        return 1
    fi
}

validar_ambiente_manual() {
    echo "Distribuição não suportada para instalação automática."
    validar_prerequisitos_smb || return 1

    if [[ "$DRIVER_GENERICO" == false ]]; then
        PPD_ARQUIVO=$(localizar_ppd)
        if [[ -z "$PPD_ARQUIVO" || ! -f "$PPD_ARQUIVO" ]]; then
            echo "ERRO: driver Brother DCP-L5512DN não encontrado."
            return 1
        fi
    fi
}

instalar_dependencias_deb() {
    local pacotes=("cups" "smbclient" "wget")
    local pacotes_faltando=()
    local atualizar_listas=false
    local pacote

    if [[ "$DRIVER_GENERICO" == false ]]; then
        if ! dpkg --print-foreign-architectures | grep -qx i386; then
            dpkg --add-architecture i386
            atualizar_listas=true
        fi
    fi

    for pacote in "${pacotes[@]}"; do
        if ! dpkg-query -W -f='${db:Status-Status}' "$pacote" 2>/dev/null | grep -qx installed; then
            pacotes_faltando+=("$pacote")
        fi
    done

    if [[ ${#pacotes_faltando[@]} -gt 0 || ( "$DRIVER_GENERICO" == false && ( -z "$PPD_ARQUIVO" || ! -f "$PPD_ARQUIVO" ) ) ]]; then
        atualizar_listas=true
    fi

    if [[ "$atualizar_listas" == true ]]; then
        apt-get update
    fi

    if [[ ${#pacotes_faltando[@]} -gt 0 ]]; then
        apt-get install -y "${pacotes_faltando[@]}" || return 1
    fi
}

instalar_dependencias_rpm() {
    local pacotes=("cups" "samba-client" "wget")
    local pacotes_faltando=()
    local pacote

    for pacote in "${pacotes[@]}"; do
        if ! rpm -q "$pacote" >/dev/null 2>&1; then
            pacotes_faltando+=("$pacote")
        fi
    done

    if [[ ${#pacotes_faltando[@]} -gt 0 ]]; then
        "$GERENCIADOR_RPM" install -y "${pacotes_faltando[@]}" || return 1
    fi
}

instalar_driver_brother() {
    PPD_ARQUIVO=$(localizar_ppd)

    if [[ -n "$PPD_ARQUIVO" && -f "$PPD_ARQUIVO" ]]; then
        echo "Driver Brother já instalado. Pulando instalação."
        return 0
    fi

    echo "Instalando driver Brother..."

    if ! wget -O "/tmp/$DRIVER_NOME" "$URL_DRIVER"; then
        echo "ERRO: não foi possível baixar o driver."
        return 1
    fi

    if [[ ! -s "/tmp/$DRIVER_NOME" ]]; then
        echo "ERRO: o arquivo do driver foi baixado vazio."
        return 1
    fi

    if [[ "$TIPO_PACOTE" == "deb" ]]; then
        if ! apt-get install -y --no-install-recommends "/tmp/$DRIVER_NOME"; then
            echo "ERRO: não foi possível instalar o driver Brother ou resolver suas dependências."
            return 1
        fi
    else
        if ! "$GERENCIADOR_RPM" install -y "/tmp/$DRIVER_NOME"; then
            echo "ERRO: não foi possível instalar o driver Brother ou resolver suas dependências."
            return 1
        fi
    fi

    PPD_ARQUIVO=$(localizar_ppd)
    if [[ -z "$PPD_ARQUIVO" || ! -f "$PPD_ARQUIVO" ]]; then
        echo "ERRO: driver instalado, mas arquivo PPD não encontrado."
        return 1
    fi
}

preparar_sistema_e_driver() {
    detectar_ambiente

    if [[ "$TIPO_PACOTE" == "manual" ]]; then
        validar_ambiente_manual || exit 1
        return 0
    fi

    trap 'rm -f "/tmp/$DRIVER_NOME"' EXIT

    if [[ "$TIPO_PACOTE" == "deb" ]]; then
        instalar_dependencias_deb || {
            echo "ERRO: não foi possível instalar os pacotes essenciais."
            exit 1
        }
    else
        instalar_dependencias_rpm || {
            echo "ERRO: não foi possível instalar os pacotes essenciais."
            exit 1
        }
    fi

    if ! systemctl enable --now cups; then
        echo "ERRO: não foi possível iniciar/ativar o serviço CUPS."
        exit 1
    fi

    if [[ "$DRIVER_GENERICO" == false ]]; then
        instalar_driver_brother || exit 1
    fi
}

solicitar_credenciais() {
    echo
    read -r -p "Digite seu usuário da rede UTFPR (ex: nome.sobrenome): " USUARIO

    if [[ -z "$USUARIO" ]]; then
        echo "ERRO: o usuário não pode ficar vazio."
        exit 1
    fi

    read -r -s -p "Digite sua senha da rede: " SENHA
    echo

    if [[ -z "$SENHA" ]]; then
        echo "ERRO: a senha não pode ficar vazia."
        exit 1
    fi
}

escolher_impressora() {
    local local_selecionado

    echo "Escolha a impressora:"
    select local_selecionado in "${IMPRESSORAS[@]}"; do
        if [[ -n "$local_selecionado" ]]; then
            LOCAL_ESCOLHIDO="$local_selecionado"
            break
        else
            echo "Opção inválida. Tente novamente."
        fi
    done
}

urlencode() {
    local LC_ALL=C
    local entrada="$1"
    local resultado=""
    local caractere
    local codigo
    local i

    for ((i = 0; i < ${#entrada}; i++)); do
        caractere="${entrada:i:1}"

        case "$caractere" in
            [a-zA-Z0-9.~_-])
                resultado+="$caractere"
                ;;
            *)
                printf -v codigo '%%%02X' "'$caractere"
                resultado+="$codigo"
                ;;
        esac
    done

    printf '%s' "$resultado"
}

cadastrar_impressora_cups() {
    local nome_impressora="${LOCAL_ESCOLHIDO}_DCPL5512DN"
    local usuario_encoded
    local senha_encoded
    local uri
    local args_ppd=()

    usuario_encoded=$(urlencode "$USUARIO")
    senha_encoded=$(urlencode "$SENHA")
    uri="smb://${DOMINIO}%5C${usuario_encoded}:${senha_encoded}@${SERVIDOR_IMPRESSORA}/${nome_impressora}"

    if [[ -f "$PPD_ARQUIVO" ]]; then
        args_ppd=(-P "$PPD_ARQUIVO")
    else
        args_ppd=(-m "$PPD_ARQUIVO")
    fi

    unset SENHA

    if lpadmin -p "$nome_impressora" \
        -v "$uri" \
        -E \
        -L "$nome_impressora" \
        "${args_ppd[@]}"; then
        echo
        echo "Impressora '$nome_impressora' instalada com sucesso!"
    else
        echo
        echo "ERRO: não foi possível cadastrar a impressora no CUPS."
        unset uri
        return 1
    fi

    unset uri
}

localizar_ppd_generico() {
    local candidato

    for candidato in \
        "drv:///sample.drv/generic.ppd" \
        "PostscriptColor.ppd" \
        "Postscript.ppd"
    do
        if lpinfo -m 2>/dev/null | grep -Fq "$candidato"; then
            echo "$candidato"
            return 0
        fi
    done

    find /usr/share/ppd /usr/share/cups/model \
        \( -type f -o -type l \) \
        \( -iname "*generic*postscript*.ppd" -o -iname "*postscript*.ppd" \) \
        ! -iname "*everywhere*" ! -iname "*raw*" \
        -print -quit 2>/dev/null
}

main() {
    while getopts ":agh" opt; do
        case "$opt" in
            a)
                APENAS_ADICIONAR=true
                ;;
            g)
                DRIVER_GENERICO=true
                ;;
            h)
                mostrar_ajuda
                exit 0
                ;;
            \?)
                echo "Opção inválida: -$OPTARG" >&2
                mostrar_ajuda >&2
                exit 1
                ;;
        esac
    done
    shift $((OPTIND - 1))

    echo "=== Instalador de Impressoras ==="
    exigir_root

    if [[ "$APENAS_ADICIONAR" == false ]]; then
        preparar_sistema_e_driver
    else
        validar_prerequisitos_smb || exit 1
    fi

    if [[ "$DRIVER_GENERICO" == true ]]; then
        PPD_ARQUIVO=$(localizar_ppd_generico)
        if [[ -z "$PPD_ARQUIVO" ]]; then
            echo "ERRO: nenhum PPD genérico encontrado."
            exit 1
        fi
    elif [[ "$APENAS_ADICIONAR" == true ]]; then
        PPD_ARQUIVO=$(localizar_ppd)
        if [[ -z "$PPD_ARQUIVO" || ! -f "$PPD_ARQUIVO" ]]; then
            echo "ERRO: PPD da impressora não encontrado. Rode sem -a ou use -g."
            exit 1
        fi
    fi

    solicitar_credenciais
    escolher_impressora
    cadastrar_impressora_cups || exit 1
}

main "$@"