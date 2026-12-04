# Deploy do InvestCase numa EC2 (AWS)

Tudo roda numa única máquina: o **Nginx** entrega o front-end e repassa `/api` e `/swagger` para a **API .NET**, que usa um **PostgreSQL** local.

```
Navegador ──http://IP──▶ Nginx (porta 80) ──┬── /          → front-end React (arquivos estáticos)
                                             ├── /api/...   → API .NET (127.0.0.1:5000)
                                             └── /swagger   → documentação da API
                                             API ──▶ PostgreSQL (localhost:5432)
```

Como o site e a API ficam no **mesmo endereço**, não há problemas de CORS nem de "conteúdo misto" (HTTPS chamando HTTP).

---

## 1. Criar a EC2 (console da AWS)

| Campo | Valor |
|---|---|
| Região | A mais próxima, por exemplo **São Paulo (sa-east-1)** |
| AMI | **Ubuntu Server 24.04 LTS** |
| Tipo | **t3.small** (2 GB, recomendado) ou **t3.micro** (1 GB: funciona, porque o script cria memória swap) |
| Key pair | Crie um novo (`.pem`) e guarde o arquivo |
| Security Group | **SSH 22 → My IP** · **HTTP 80 → Anywhere (0.0.0.0/0)** |
| Armazenamento | **20 GB gp3** |

## 2. Conectar por SSH

Opção mais simples: no console da EC2, selecione a instância → **Connect** → **EC2 Instance Connect** → **Connect** (abre um terminal no navegador).

Ou, pelo terminal do seu computador:

```bash
chmod 400 ~/Downloads/sua-chave.pem
```

```bash
ssh -i ~/Downloads/sua-chave.pem ubuntu@IP-PUBLICO-DA-EC2
```

## 3. Rodar o script de instalação

```bash
curl -fsSLO https://raw.githubusercontent.com/juliocmcunha/senac-startup-connect-back-end/main/deploy/setup-ec2.sh
```

```bash
sudo bash setup-ec2.sh
```

O script leva de 5 a 10 minutos e faz, em ordem:

1. Cria **2 GB de swap** quando a máquina tem pouca memória.
2. Instala **PostgreSQL, Nginx, Git e .NET 10 SDK**.
3. Instala o **Node.js 22**.
4. Baixa os dois repositórios do GitHub (branch `main`).
5. Cria o **usuário e o banco `investcase`** no PostgreSQL, com uma senha aleatória guardada em `/etc/investcase/db_password`.
6. Grava a configuração da API em `/etc/investcase/api.env`.
7. Compila a API e a registra como serviço (`investcase-api`), que reinicia sozinho se cair ou se a máquina reiniciar.
8. Compila o front-end com `VITE_API_URL=/api`.
9. Configura o **Nginx** na porta 80.

No final, ele mostra os endereços:

```
InvestCase no ar!
  Site:     http://IP-PUBLICO
  Swagger:  http://IP-PUBLICO/swagger
  Health:   http://IP-PUBLICO/api/Health
```

Contas de demonstração (senha `Demo@123`): `rafael@investcase.demo` (investidor) e `nordestepay@investcase.demo` (startup).

## 4. Atualizar depois de mudanças no código

Depois de fazer merge no `main` do GitHub, conecte na EC2 e rode o script de novo. Ele baixa o código novo, recompila e reinicia, **mantendo os dados do banco**:

```bash
sudo bash setup-ec2.sh
```

Para publicar outra branch (por exemplo, antes do merge):

```bash
sudo BACK_BRANCH=minha-branch FRONT_BRANCH=outra-branch bash setup-ec2.sh
```

## 5. Comandos úteis na EC2

| Para | Comando |
|---|---|
| Ver os logs da API em tempo real | `sudo journalctl -u investcase-api -f` |
| Reiniciar a API | `sudo systemctl restart investcase-api` |
| Ver se a API está rodando | `sudo systemctl status investcase-api` |
| Testar a API de dentro da máquina | `curl http://localhost/api/Health` |
| Logs de erro do Nginx | `sudo tail -f /var/log/nginx/error.log` |
| Abrir o banco | `sudo -u postgres psql investcase` |

## 6. Problemas comuns

| Sintoma | Causa provável | Solução |
|---|---|---|
| O site não abre (o navegador fica carregando) | Porta 80 fechada | Security Group → Inbound rules → HTTP 80 de 0.0.0.0/0 |
| Abre `https://...` e não carrega | Não há HTTPS configurado | Use **`http://`** no endereço |
| **502 Bad Gateway** | A API não está rodando | `sudo journalctl -u investcase-api -n 50` para ver o erro |
| O IP mudou | A instância foi parada e iniciada de novo | Use o IP novo ou associe um **Elastic IP** (cobrado enquanto a instância estiver parada) |
| O script parou no passo 7 ou 8 | Falta de memória numa t3.micro | Rode o script de novo (o swap já estará ativo) |

## 7. Depois da avaliação

Para não consumir créditos à toa: **EC2 → Instances → Instance state → Terminate**. Também confira se não sobrou um Elastic IP ou um volume EBS solto.

## Configurações da API usadas no servidor

O script grava estas variáveis de ambiente em `/etc/investcase/api.env`:

| Variável | Valor | Efeito |
|---|---|---|
| `ASPNETCORE_ENVIRONMENT` | `Production` | Modo de produção |
| `ASPNETCORE_URLS` | `http://127.0.0.1:5000` | A API só escuta localmente. O acesso externo passa pelo Nginx |
| `ConnectionStrings__DefaultConnection` | (senha gerada) | Conexão com o PostgreSQL local |
| `Database__ApplyMigrationsOnStartup` | `true` | Cria e atualiza as tabelas ao iniciar |
| `Database__SeedDemoData` | `true` | Cria as contas de demonstração se o banco estiver vazio |
| `Swagger__Enabled` | `true` | Deixa o Swagger disponível para o professor |
