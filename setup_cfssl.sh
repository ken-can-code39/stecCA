#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2154
set -Eeuo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
cd "$SCRIPT_DIR"

# Ask if password and README are done.
read -r -p "Have you read the readme and setup the right informations and your credentials? [y/N] " response
response=${response,,}    # tolower
if [[ "$response" =~ ^(yes|y)$ ]]
then
    # Install the pinned toolchain prerequisites.
    GO_VERSION="1.27.4"
    apt-get install -y software-properties-common gpg rsync jq curl ca-certificates
    add-apt-repository ppa:longsleep/golang-backports
    apt-get update
    # add-apt-repository configures the PPA key through apt's keyring.
    apt-get upgrade -y
    apt-get install -y golang-go
    case "$(go version)" in
        *"go${GO_VERSION}"*) ;;
        *) echo "Expected Go ${GO_VERSION}; found $(go version)"; exit 1 ;;
    esac

    # Setup password from password config file.
    # shellcheck source=creds.env
    source ./creds.env

    json="postgres://${user}:${dbpass}@localhost/cfssl?sslmode=disable"
    jq '.data_source = $json' --arg json "$json" ./db_config_template.json > ./db_config.json.tmp
    mv ./db_config.json.tmp ./db_config.json

    sed -i "s/^POSTGRES_USER=.*$/POSTGRES_USER=$user/" ./lemur_db.env ./database.env
    sed -i "s/^POSTGRES_PASSWORD=.*$/POSTGRES_PASSWORD=$dbpass/" ./lemur_db.env ./database.env
    sed -i "s/^LEMUR_ADMIN_PASSWORD=.*$/LEMUR_ADMIN_PASSWORD=$lempass/" ./lemur.env ./database.env
    unset lempass

    #setup cfss env
    if ! id cfssl >/dev/null 2>&1; then
        useradd --system --home-dir /nonexistent --shell /usr/sbin/nologin cfssl
    fi
    install -d -o cfssl -g cfssl -m 0750 /etc/cfssl /etc/cfssl/certs

    # Install pinned tool versions for reproducible deployments.
    CFSSL_VERSION="v1.7.2"
    GOOSE_VERSION="8488cc47d90c"
    GOOSE_PACKAGE="bitbucket.org/liamstask/goose/cmd/goose"
    go install "github.com/cloudflare/cfssl/cmd/cfssl@${CFSSL_VERSION}"
    go install "github.com/cloudflare/cfssl/cmd/cfssljson@${CFSSL_VERSION}"
    go install "github.com/cloudflare/cfssl/cmd/ocspdump@${CFSSL_VERSION}"
    go install "github.com/cloudflare/cfssl/cmd/ocspserve@${CFSSL_VERSION}"
    go install "${GOOSE_PACKAGE}@${GOOSE_VERSION}"
    install -m 0755 "$HOME/go/bin/cfssl" /usr/local/bin/cfssl
    install -m 0755 "$HOME/go/bin/cfssljson" /usr/local/bin/cfssljson
    install -m 0755 "$HOME/go/bin/ocspdump" /usr/local/bin/ocspdump
    install -m 0755 "$HOME/go/bin/ocspserve" /usr/local/bin/ocspserve
    install -m 0755 "$HOME/go/bin/goose" /usr/local/bin/goose

    cp ./db_config.json /etc/cfssl/
    
    chown -R cfssl:cfssl /etc/cfssl

    rsync -avzhp ./csr_root_ca.json ./csr_intermediate_ca.json ./cfssl-config.json /etc/cfssl/certs/

    if [[ ! -s /etc/cfssl/certs/intermediate_ca.pem ]]; then
        cfssl gencert -initca /etc/cfssl/certs/csr_root_ca.json | cfssljson -bare /etc/cfssl/certs/root_ca
        cfssl gencert -initca /etc/cfssl/certs/csr_intermediate_ca.json | cfssljson -bare /etc/cfssl/certs/intermediate_ca
        cfssl sign -ca /etc/cfssl/certs/root_ca.pem -ca-key /etc/cfssl/certs/root_ca-key.pem -config="/etc/cfssl/certs/cfssl-config.json" -profile="intermediate" /etc/cfssl/certs/intermediate_ca.csr | cfssljson -bare /etc/cfssl/certs/intermediate_ca

        echo "The root CA private key must leave this host and must never be used by the online CA."
        echo "Copy /etc/cfssl/certs/root_ca.pem and /etc/cfssl/certs/root_ca-key.pem to encrypted offline storage now."
        read -r -p "Confirm the offline backup is complete before deleting the online root key [y/N] " root_backup
        root_backup=${root_backup,,}
        if [[ "$root_backup" != "y" && "$root_backup" != "yes" ]]; then
            echo "Root key was not removed; aborting for safety."
            exit 1
        fi
        shred -u /etc/cfssl/certs/root_ca-key.pem
        rm -f /etc/cfssl/certs/root_ca.csr
    fi

    if [[ ! -s /etc/cfssl/certs/ocsp.pem ]]; then
        cfssl gencert -ca /etc/cfssl/certs/intermediate_ca.pem -ca-key /etc/cfssl/certs/intermediate_ca-key.pem -config="/etc/cfssl/certs/cfssl-config.json" -profile="ocsp" ocsp.csr.json | cfssljson -bare /etc/cfssl/certs/ocsp
    fi

    chown -R cfssl:cfssl /etc/cfssl

    CFSSL_DB_CONF=$(find "$HOME/go/pkg/mod/github.com/cloudflare/cfssl@${CFSSL_VERSION#v}" -path '*/certdb/pg/dbconf.yml' -print -quit)
    test -n "$CFSSL_DB_CONF"
    if ! grep -q '^custom:' "$CFSSL_DB_CONF"; then
        cat >> "$CFSSL_DB_CONF" <<EOF
custom:
  driver: postgres
  open: user=$user password=$dbpass dbname=cfssl sslmode=disable
EOF
    fi

    unset user
    unset dbpass

    #setup services and fw
    rsync -avzhp ./cfssl.service ./ocsp.service /etc/systemd/system/

    echo "Now, paste the generated pem certs (not the key) in lemur configuration (edit bottom of lemur.conf.py) and set the address of the ca (this machine address (localhost?) or DNS name) then press ENTER"
    echo "ROOT"
    cat /etc/cfssl/certs/root_ca.pem
    echo "INTERMEDIATE"
    cat /etc/cfssl/certs/intermediate_ca.pem
    read -r -p "Press Enter to continue" </dev/tty

    ufw allow 8889 #or change here to make your firewall allow oscp requests
    ufw allow from 192.168.48.4 to any port 8888 #or change here to make your firewall allow request to your ca only from lemur container

    LEMUR_VERSION="v1.9.3"
    LEMUR_ARCHIVE_SHA256="1968ead7fcf2cc6239f14a39b96df9477161ffd8b6112fd986ad5ef07494cff2"
    LEMUR_ARCHIVE="/tmp/lemur-${LEMUR_VERSION}.tar.gz"
    rm -rf lemur-build-docker/lemur "$LEMUR_ARCHIVE"
    curl --fail --location --silent --show-error \
        "https://github.com/Netflix/lemur/archive/refs/tags/${LEMUR_VERSION}.tar.gz" \
        --output "$LEMUR_ARCHIVE"
    echo "${LEMUR_ARCHIVE_SHA256}  ${LEMUR_ARCHIVE}" | sha256sum --check --strict
    tar -xzf "$LEMUR_ARCHIVE" -C lemur-build-docker
    mv "lemur-build-docker/lemur-${LEMUR_VERSION#v}" lemur-build-docker/lemur

    install -d -m 0700 lemur_keys
    python3 gensec.py

    #start everything
    docker compose up -d --build

    CFSSL_MIGRATIONS=$(find "$HOME/go/pkg/mod/github.com/cloudflare/cfssl@${CFSSL_VERSION#v}" -path '*/certdb/pg' -type d -print -quit)
    test -n "$CFSSL_MIGRATIONS"
    goose --env custom -path "$CFSSL_MIGRATIONS" up

    systemctl daemon-reload
    systemctl enable cfssl.service
    systemctl enable ocsp.service
    systemctl start cfssl.service
    systemctl start ocsp.service

    cfssl ocspdump -loglevel=0 -db-config /etc/cfssl/db_config.json > /etc/cfssl/ocspdump
    test -s /etc/cfssl/ocspdump
    # The OCSP systemd unit refreshes and serves this response database.

    docker compose restart

    exit 0
else
    echo "Read the readme, and configure everything!"
    sleep 2

    nano ./creds.env
fi

exit 1
