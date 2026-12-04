#!/usr/bin/env bash
# =============================================================================
# InvestCase: instalação completa numa EC2 Ubuntu 24.04 (uma única máquina)
#
#   Navegador ──http://IP──▶ Nginx ──┬── /           → front-end React (arquivos estáticos)
#                                     ├── /api/...    → API .NET (127.0.0.1:5000)
#                                     └── /swagger    → documentação da API
#                                     API ──▶ PostgreSQL (localhost)
#
# Uso (na EC2):   sudo bash setup-ec2.sh
# Rodar de novo atualiza o código a partir do GitHub e reinicia tudo (os dados do banco são mantidos).
#
# Variáveis opcionais:
#   BACK_BRANCH=main FRONT_BRANCH=main sudo -E bash setup-ec2.sh
#   BACK_REPO / FRONT_REPO   URLs dos repositórios
#   SEED_DEMO_DATA=false     não cria as contas de demonstração
# =============================================================================
set -euo pipefail

BACK_REPO="${BACK_REPO:-https://github.com/juliocmcunha/senac-startup-connect-back-end.git}"
FRONT_REPO="${FRONT_REPO:-https://github.com/juliocmcunha/senac-startup-connect-front-end.git}"
BACK_BRANCH="${BACK_BRANCH:-main}"
FRONT_BRANCH="${FRONT_BRANCH:-main}"
SEED_DEMO_DATA="${SEED_DEMO_DATA:-true}"

APP_DIR=/opt/investcase
SRC_DIR=$APP_DIR/src
API_DIR=$APP_DIR/api
WEB_DIR=/var/www/investcase
CONF_DIR=/etc/investcase
APP_USER=investcase

step() { echo; echo "==> $*"; }

if [[ $EUID -ne 0 ]]; then echo "Rode com sudo: sudo bash $0"; exit 1; fi

# -----------------------------------------------------------------------------
step "1/9 Memória extra (swap): a t3.micro tem só 1 GB e o build do .NET/React precisa de mais"
if ! swapon --show=NAME --noheadings | grep -qx /swapfile; then
  if [[ $(awk '/MemTotal/ {print $2}' /proc/meminfo) -lt 3000000 ]]; then
    fallocate -l 2G /swapfile && chmod 600 /swapfile && mkswap /swapfile >/dev/null && swapon /swapfile
    grep -q '^/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
    echo "Swap de 2 GB criado."
  fi
else
  echo "Swap já existe."
fi

# -----------------------------------------------------------------------------
step "2/9 Pacotes: PostgreSQL, Nginx, Git, .NET 10 SDK"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq postgresql nginx git curl ca-certificates dotnet-sdk-10.0 >/dev/null
echo ".NET $(dotnet --version) · $(psql --version)"

# -----------------------------------------------------------------------------
step "3/9 Node.js 22 (o Vite 8 precisa de Node 20 ou mais recente)"
NODE_MAJOR=$(node -v 2>/dev/null | sed -E 's/^v([0-9]+).*/\1/' || echo 0)
if [[ "${NODE_MAJOR:-0}" -lt 20 ]]; then
  curl -fsSL https://deb.nodesource.com/setup_22.x | bash - >/dev/null
  apt-get install -y -qq nodejs >/dev/null
fi
echo "Node $(node -v)"

# -----------------------------------------------------------------------------
step "4/9 Código-fonte do GitHub"
mkdir -p "$SRC_DIR"
clone_or_update() { # $1=url $2=branch $3=pasta
  if [[ -d "$3/.git" ]]; then
    git -C "$3" fetch --depth 1 origin "$2" && git -C "$3" reset --hard FETCH_HEAD
  else
    git clone --depth 1 --branch "$2" "$1" "$3"
  fi
  echo "$(basename "$3"): $(git -C "$3" log --oneline -1)"
}
clone_or_update "$BACK_REPO" "$BACK_BRANCH" "$SRC_DIR/back-end"
clone_or_update "$FRONT_REPO" "$FRONT_BRANCH" "$SRC_DIR/front-end"

# -----------------------------------------------------------------------------
step "5/9 Banco de dados PostgreSQL (usuário e banco 'investcase')"
mkdir -p "$CONF_DIR" && chmod 700 "$CONF_DIR"
if [[ ! -f $CONF_DIR/db_password ]]; then
  # Senha aleatória gerada uma única vez e guardada só nesta máquina.
  openssl rand -hex 24 > "$CONF_DIR/db_password"
  chmod 600 "$CONF_DIR/db_password"
fi
DB_PASSWORD=$(cat "$CONF_DIR/db_password")
pg() { sudo -u postgres psql -qtAc "$1"; }
[[ "$(pg "SELECT 1 FROM pg_roles WHERE rolname='investcase'")" == 1 ]] \
  || sudo -u postgres psql -qc "CREATE ROLE investcase LOGIN PASSWORD '$DB_PASSWORD';"
sudo -u postgres psql -qc "ALTER ROLE investcase PASSWORD '$DB_PASSWORD';"
[[ "$(pg "SELECT 1 FROM pg_database WHERE datname='investcase'")" == 1 ]] \
  || sudo -u postgres psql -qc "CREATE DATABASE investcase OWNER investcase;"
echo "Banco pronto."

# -----------------------------------------------------------------------------
step "6/9 Configuração da API ($CONF_DIR/api.env)"
cat > "$CONF_DIR/api.env" <<EOF
ASPNETCORE_ENVIRONMENT=Production
ASPNETCORE_URLS=http://127.0.0.1:5000
ConnectionStrings__DefaultConnection=Host=localhost;Port=5432;Database=investcase;Username=investcase;Password=$DB_PASSWORD
Database__ApplyMigrationsOnStartup=true
Database__SeedDemoData=$SEED_DEMO_DATA
Swagger__Enabled=true
EOF
chmod 600 "$CONF_DIR/api.env"

# -----------------------------------------------------------------------------
step "7/9 Compilando e publicando a API .NET"
id -u $APP_USER >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin $APP_USER
export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
dotnet publish "$SRC_DIR/back-end/InvestCase.API.csproj" -c Release -o "$API_DIR" -v quiet --nologo
chown -R $APP_USER:$APP_USER "$API_DIR"

cat > /etc/systemd/system/investcase-api.service <<EOF
[Unit]
Description=InvestCase API (.NET)
After=network.target postgresql.service
Requires=postgresql.service

[Service]
User=$APP_USER
WorkingDirectory=$API_DIR
ExecStart=/usr/bin/dotnet $API_DIR/InvestCase.API.dll
EnvironmentFile=$CONF_DIR/api.env
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --now investcase-api >/dev/null 2>&1
systemctl restart investcase-api

# -----------------------------------------------------------------------------
step "8/9 Compilando o front-end React (a API fica no mesmo endereço, em /api)"
cd "$SRC_DIR/front-end"
npm ci --no-audit --no-fund --loglevel=error
VITE_API_URL=/api npm run build --silent
mkdir -p "$WEB_DIR"
rm -rf "${WEB_DIR:?}"/*
cp -r dist/* "$WEB_DIR"/

# -----------------------------------------------------------------------------
step "9/9 Nginx: site na porta 80"
cat > /etc/nginx/sites-available/investcase <<'EOF'
server {
    listen 80 default_server;
    server_name _;

    root /var/www/investcase;
    index index.html;

    # API e Swagger: repassados para o .NET
    location /api/ {
        proxy_pass         http://127.0.0.1:5000;
        proxy_http_version 1.1;
        proxy_set_header   Host $host;
        proxy_set_header   X-Real-IP $remote_addr;
        proxy_set_header   X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header   X-Forwarded-Proto $scheme;
    }
    location /swagger {
        proxy_pass         http://127.0.0.1:5000;
        proxy_set_header   Host $host;
    }

    # Front-end: qualquer outra rota devolve o index.html (aplicação React de página única)
    location / {
        try_files $uri $uri/ /index.html;
    }
}
EOF
ln -sf /etc/nginx/sites-available/investcase /etc/nginx/sites-enabled/investcase
rm -f /etc/nginx/sites-enabled/default
nginx -t -q
systemctl enable nginx >/dev/null 2>&1
systemctl reload nginx || systemctl restart nginx

# -----------------------------------------------------------------------------
step "Verificando"
for i in $(seq 1 30); do
  if curl -fs http://127.0.0.1/api/Health >/dev/null 2>&1; then break; fi
  sleep 2
done
echo "Health: $(curl -s http://127.0.0.1/api/Health || echo 'sem resposta')"

# Public IP from the EC2 instance metadata service (IMDSv2)
TOKEN=$(curl -fs -m 2 -X PUT http://169.254.169.254/latest/api/token -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' || true)
PUBLIC_IP=$(curl -fs -m 2 -H "X-aws-ec2-metadata-token: $TOKEN" http://169.254.169.254/latest/meta-data/public-ipv4 || true)
[[ "$PUBLIC_IP" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || PUBLIC_IP="SEU-IP-PUBLICO"

cat <<EOF

=============================================================
 InvestCase no ar!
   Site:     http://$PUBLIC_IP
   Swagger:  http://$PUBLIC_IP/swagger
   Health:   http://$PUBLIC_IP/api/Health
 Contas de demonstração (senha Demo@123):
   investidor: rafael@investcase.demo · startup: nordestepay@investcase.demo
 Logs da API:  sudo journalctl -u investcase-api -f
=============================================================
EOF
