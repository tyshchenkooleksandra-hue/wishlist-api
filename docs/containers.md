# Лабораторна 5 — контейнеризація (wishlist-api)

Документ описує образ API, стек у Docker Compose, публікацію образу в GHCR і діагностику.
Образ інтерфейсу описано в [wishlist-ui/docs/containers.md](https://github.com/tyshchenkooleksandra-hue/wishlist-ui/blob/main/docs/containers.md).

## Запуск стеку

Обидва репозиторії клонуються поруч в одну теку:

```bash
git clone https://github.com/tyshchenkooleksandra-hue/wishlist-api.git
git clone https://github.com/tyshchenkooleksandra-hue/wishlist-ui.git
cd wishlist-api
cp .env.example .env        # заповнити POSTGRES_PASSWORD і SECRET_KEY
docker compose up -d --build
```

| Адреса | Що там |
|---|---|
| http://localhost:8080 | інтерфейс (nginx) |
| http://localhost:8000/health | стан API |
| http://localhost:8000/docs | Swagger API |

Postgres і Redis портів назовні не мають — до них звертається лише API всередині мережі compose
(за іменами сервісів `postgres` і `redis`).

## 1. Образ API

[`Dockerfile`](../Dockerfile), [`.dockerignore`](../.dockerignore).

| Вимога | Як виконано |
|---|---|
| Тонка базова версія з конкретною версією | `python:3.11-slim` (3.11 — та сама версія, що в CI) |
| Залежності окремим шаром, без кешу pip | `COPY requirements.txt` → `pip install --no-cache-dir`, лише потім `COPY . .` |
| Не root | `useradd --uid 10001 app`, `USER app` |
| Слухає 0.0.0.0 | `CMD ["uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8000"]` |
| Exec-форма CMD | uvicorn — PID 1, сам отримує SIGTERM |
| `.dockerignore` | `.git`, `.env`, `tests/`, `.venv`, `__pycache__`, звіти покриття, dev-інструменти |
| Конфігурація через змінні середовища | `DB_*`, `REDIS_URL`, `SECRET_KEY`, `ALGORITHM`, `ALLOWED_ORIGINS` задає compose |

Перевірки:

```text
$ docker compose exec api whoami
app

$ docker compose exec api ls -a
. .. alembic alembic.ini auth.py crud.py database.py main.py models.py requirements.txt run.py schemas.py setup.py
```

Немає `.git`, `.env`, `tests`, `.venv`, `__pycache__`.

Повторна збірка після зміни коду — шари із залежностями беруться з кешу, перевиконується лише `COPY . .`:

```text
#11 [4/6] COPY requirements.txt .
#11 CACHED
#12 [5/6] RUN pip install --no-cache-dir -r requirements.txt
#12 CACHED
#13 [6/6] COPY --chown=app:app . .
```

Зупинка — без 10-секундного очікування й примусового SIGKILL:

```text
$ time docker stop wishlist-api-1
real    0m2.010s

$ docker logs --tail 4 wishlist-api-1
INFO:     Shutting down
INFO:     Waiting for application shutdown.
INFO:     Application shutdown complete.
INFO:     Finished server process [1]
```

Розмір образу: **300 MB** (`docker image ls wishlist-api:local`).

## 2. Стек у Docker Compose

[`compose.yaml`](../compose.yaml), [`.env.example`](../.env.example).

| Вимога | Як виконано |
|---|---|
| Образи збираються з Dockerfile | `api: build: .`, `ui: build: context: ../wishlist-ui` |
| Перевірка стану в кожного сервісу | postgres — `pg_isready`, redis — `redis-cli ping`, api — запит `/health`, ui — `wget /` |
| API стартує після готовності баз | `depends_on: … condition: service_healthy` |
| Дані Postgres у іменованому томі | `pgdata:/var/lib/postgresql/data` |
| Секрети в `.env`, без значень за замовчуванням | `${POSTGRES_PASSWORD:?…}`, `${SECRET_KEY:?…}`; у `.env.example` вони порожні |
| Назовні лише UI та API | `ports` є тільки в `api` і `ui` |
| Політика перезапуску | `restart: unless-stopped` |

Без пароля compose навіть не запуститься:

```text
$ docker compose config
error while interpolating x-api-env.DB_PASSWORD: required variable POSTGRES_PASSWORD is missing a value: задайте POSTGRES_PASSWORD у .env
```

Стан стеку:

```text
$ docker compose ps
SERVICE    STATUS                    PORTS
api        Up 18 seconds (healthy)   0.0.0.0:8000->8000/tcp, [::]:8000->8000/tcp
postgres   Up About a minute (healthy) 5432/tcp
redis      Up About a minute (healthy) 6379/tcp
ui         Up 12 seconds (healthy)   0.0.0.0:8080->8080/tcp, [::]:8080->8080/tcp
```

### Доказ роботи тому

```text
$ curl -X POST localhost:8000/register ...
{"email":"oleksandra@example.com","full_name":null,"id":1,"created_at":"2026-12-02T04:39:49.297089Z"}

$ docker compose exec postgres psql -U wishlist -d wishlist -c "SELECT id, email FROM users;"
 id |         email
----+------------------------
  1 | oleksandra@example.com
(1 row)

$ docker compose down
$ docker compose up -d --wait
$ docker compose exec postgres psql -U wishlist -d wishlist -c "SELECT id, email FROM users;"
 id |         email
----+------------------------
  1 | oleksandra@example.com
(1 row)

$ docker compose down -v
 Volume wishlist_pgdata Removed
$ docker compose up -d --wait
$ docker compose exec postgres psql -U wishlist -d wishlist -c "SELECT id, email FROM users;"
 id | email
----+-------
(0 rows)
```

`docker compose down` видаляє контейнери й мережу, але не іменовані томи: після `up` Postgres
знову монтує `wishlist_pgdata` і бачить ті самі файли бази — користувач на місці.
`docker compose down -v` видаляє й томи: Postgres стартує з порожнім каталогом даних, створює
нову базу, і даних більше немає. Тому `-v` — лише коли дані справді треба стерти.

## 3. Образ у реєстрі

Задачі `image` і `scan` у [`.github/workflows/ci.yml`](../.github/workflows/ci.yml).

| Подія | Що відбувається | Теги |
|---|---|---|
| pull request | образ збирається (лише amd64), нікуди не публікується | — |
| push у main | збірка amd64 + arm64 і публікація | `sha-<коміт>`, `main` |
| тег `v1.0.0` | збірка amd64 + arm64 і публікація | `1.0.0`, `1.0`, `1`, `latest` |

- Задача `image` чекає на `lint` і `test` (`needs`) — неперевірений код в образ не потрапляє.
- Права задані явно: для всього конвеєра `contents: read`, задачі `image` додатково `packages: write`;
  вхід у GHCR — через `GITHUB_TOKEN`, жодних особистих токенів.
- `Build image (docker)` додано до обов'язкових перевірок ruleset гілки main.
- Пакет `wishlist-api` зроблено публічним, реліз — [v1.0.0](https://github.com/tyshchenkooleksandra-hue/wishlist-api/releases/tag/v1.0.0).

![Пакет wishlist-api у GHCR: Public, теги main / sha-2311c64 і latest / 1 / 1.0 / 1.0.0](assets/04-ghcr-package.jpg)

Завантаження без входу в реєстр:

```text
$ docker logout ghcr.io
$ docker pull ghcr.io/tyshchenkooleksandra-hue/wishlist-api:1.0.0
1.0.0: Pulling from tyshchenkooleksandra-hue/wishlist-api
Digest: sha256:3356a1e7b66edca076f4d96016fa8b019f27d2c84ac287ba483f2cc94f019c7e
Status: Downloaded newer image for ghcr.io/tyshchenkooleksandra-hue/wishlist-api:1.0.0
ghcr.io/tyshchenkooleksandra-hue/wishlist-api:1.0.0
```

## 4. Діагностика: «сервіс піднявся, але недоступний»

**Поломка.** API запущено з `--host 127.0.0.1` замість `0.0.0.0` (тимчасовий override-файл з іншою
командою `uvicorn`). Симптом: `curl http://localhost:8000/health` → `Empty reply from server`.

Пошук причини за чек-листом з лекції:

| Крок | Команда | Вивід | Висновок |
|---|---|---|---|
| 1. Контейнер живий? | `docker compose ps` | `api  Up 7 seconds (healthy)` | процес працює, і навіть healthcheck зелений — він стукає зсередини контейнера на 127.0.0.1 |
| 2. Що в журналі? | `docker compose logs api` | `Application startup complete.` | застосунок не впав, помилок немає |
| 3. На якій адресі слухає? | `docker compose logs api` | `Uvicorn running on http://127.0.0.1:8000` | **причина**: слухає лише loopback усередині контейнера |
| 4. Порт опубліковано правильно? | `docker compose port api 8000` | `0.0.0.0:8000` | публікація порту правильна, справа не в ній |
| 5. Запит зсередини мережі | `docker compose exec ui wget -qO- http://api:8000/health` | `wget: can't connect to remote host (172.20.0.4): Connection refused` | інші контейнери теж не достукуються — підтверджує крок 3 |

**Виправлення.** Повернути `--host 0.0.0.0` (як у `Dockerfile`) і перезапустити сервіс:

```text
$ docker compose up -d --wait api
$ docker compose logs api
api-1  | INFO:     Uvicorn running on http://0.0.0.0:8000 (Press CTRL+C to quit)
$ curl -sS http://localhost:8000/health
{"status":"healthy","redis":"healthy","timestamp":"2026-12-02T04:41:34.765829"}
$ docker compose exec ui wget -qO- http://api:8000/health
{"status":"healthy","redis":"healthy","timestamp":"2026-12-02T04:41:35.666608"}
```

**Висновок.** «healthy» у `docker compose ps` ще не означає «доступний ззовні»: healthcheck
виконується всередині контейнера. 127.0.0.1 у контейнері — це сам контейнер, а не ваша машина.

### Ще один реальний випадок під час роботи

Під час першого запуску UI мав статус `unhealthy`, хоча сторінка в браузері відкривалась.

```text
$ docker inspect --format '{{json .State.Health.Log}}' wishlist-ui-1
... "Output":"wget: can't connect to remote host: Connection refused" ...
```

Причина: у healthcheck стояло `http://localhost:8080/`, а в Alpine `localhost` спершу
розв'язується в IPv6 `::1`, тоді як nginx слухав лише IPv4 (`listen 8080`). Виправлено адресою
`127.0.0.1` у перевірках стану.

## Бонус 1. Режим розробки

```bash
docker compose --profile dev watch
```

Сервіси `api-dev` і `ui-dev` мають `profiles: [dev]` — звичайний `docker compose up` їх не запускає.

- **API** (http://localhost:8001): `uvicorn --reload` + `develop.watch`. Дія `sync` копіює змінені
  файли в контейнер, і uvicorn перезапускає застосунок за секунду. Зміна `requirements.txt` —
  дія `rebuild`: образ перезбирається, бо нові пакети треба встановити.
- **UI** (http://localhost:5173): Vite dev server у `node:24-alpine`, код підключено томом
  `../wishlist-ui:/app`, тож Vite одразу бачить правки (hot reload).
  `node_modules` — в окремому іменованому томі `ui_node_modules` поверх bind mount: інакше в контейнер
  потрапили б пакети, встановлені на Windows (нативні модулі, наприклад esbuild і rollup, зібрані під
  іншу ОС, у Linux не запускаються), або навпаки, `npm ci` у контейнері перезаписав би теку на диску
  хоста. Окремий том ізолює залежності контейнера від хоста.
- Тут `VITE_API_BASE` задано як `environment`, і це працює: dev server читає змінні під час роботи,
  на відміну від робочого образу, де адреса вшита під час збірки.

Перевірка (`docker compose --profile dev watch`):

```text
$ curl -s localhost:8001/health
{"status":"healthy","redis":"healthy","timestamp":"2026-12-02T05:18:23.135162"}

# у main.py до відповіді /health додано поле "mode": "dev-watch"
Syncing service "api-dev" after 2 changes were detected
api-dev-1  | WARNING:  StatReload detected changes in 'main.py'. Reloading...
api-dev-1  | INFO:     Application startup complete.

$ curl -s localhost:8001/health
{"status":"healthy","mode":"dev-watch","redis":"healthy","timestamp":"2026-12-02T05:18:29.570336"}

# у requirements.txt додано рядок
Rebuilding service(s) ["api-dev"] after changes were detected...
 Image wishlist-api:dev Built
 Container wishlist-api-dev-1 Recreated
 Container wishlist-api-dev-1 Started
```

Зміна коду з'являється за кілька секунд без перезбирання образу; зміна залежностей перезбирає образ
і перестворює контейнер. Обидві тестові правки після перевірки скасовано.

## Бонус 2. Сканування образу (Trivy)

Задача `scan` збирає образ і перевіряє його Trivy на вразливості рівня CRITICAL і HIGH.
`exit-code: "0"` — знахідки не зупиняють конвеєр; звіт зберігається артефактом `trivy-report`.
Дія закріплена за SHA коміту, а не за тегом.

Результат для `wishlist-api` (артефакт `trivy-report` у запуску CI):

```text
wishlist-api:scan (debian 13.8)
Total: 54 (HIGH: 54, CRITICAL: 0)

Python (python-pkg)
Total: 31 (HIGH: 28, CRITICAL: 3)
```

**Звідки знахідки:** переважно із застарілих закріплених версій Python-залежностей у `requirements.txt`
(python-jose 3.3.0, anyio 3.7.1, starlette 0.27.0, python-multipart 0.0.6 — для більшості вже є виправлені версії),
решта — системні пакети базового образу Debian (util-linux, openssl, ncurses), здебільшого ще без виправлень.
Для `wishlist-ui` усі 30 знахідок — у пакетах Alpine базового образу nginx (nginx, musl, openssl, curl), усі вже виправлені в новіших версіях.

## Бонус 3. Багатоархітектурний образ

На push у main і тегах образ збирається для `linux/amd64` і `linux/arm64` (QEMU + buildx)
і публікується під одним тегом — Docker сам обирає потрібну архітектуру.

```text
$ docker buildx imagetools inspect ghcr.io/tyshchenkooleksandra-hue/wishlist-api:1.0.0
Name:      ghcr.io/tyshchenkooleksandra-hue/wishlist-api:1.0.0
MediaType: application/vnd.oci.image.index.v1+json
Manifests:
  Name:        ghcr.io/tyshchenkooleksandra-hue/wishlist-api:1.0.0@sha256:334228d30459582763e94947e9658450197c10efa18c4dc46753b0497143383e
  MediaType:   application/vnd.oci.image.manifest.v1+json
  Platform:    linux/amd64

  Name:        ghcr.io/tyshchenkooleksandra-hue/wishlist-api:1.0.0@sha256:4342b5a6a8021abb9a3a2d5f64a28f856bcd808beecdbb7e42cb64e13e8f4034
  MediaType:   application/vnd.oci.image.manifest.v1+json
  Platform:    linux/arm64
```

Під тегом `1.0.0` лежить індекс (`image.index`) з двома образами: `linux/amd64` і `linux/arm64`.
Ще два записи `unknown/unknown` — це атестації збірки (provenance), які buildx додає автоматично.
