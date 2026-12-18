# От коммита до деплоя

Семинар наставника, ДЗ 3, модуль 2.

Для Flask-приложения настроил сборку и тесты в GitHub Actions. Через JFrog Container Registry (JCR) развернул версии `1.0.0` и `1.0.1`, затем проверил откат. Вернуться на `1.0.0` удалось за 4 секунды.

Задание и исходный код взял из `vladoky/pipeline-lab-students` (коммит `8adaaf6`).

## Занятие 1. Сборка, сканирование и первый деплой

### Шаги 0 и 1. Подготовка и локальная проверка

В первый коммит вошли приложение, тесты и конфигурация JCR с PostgreSQL. Пароль базы и ключ реестра создал локально. Порты стенда доступны только на `127.0.0.1`.

![Репозиторий после первого push](report/00-init.png)

```bash
python3 -m venv venv
. venv/bin/activate
pip install -r app/requirements-dev.txt
ruff check app
pytest app/tests -v
python -m flask --app app/app.py run --port 8000
```

Сначала запустил проверки локально, чтобы увидеть ошибки до отправки кода на GitHub. Ruff замечаний не выдал, все три теста прошли за 0,17 с. Затем проверил оба адреса через `curl`.

```console
$ curl localhost:8000
{"service":"demo-app","version":"dev"}
$ curl localhost:8000/health
{"status":"ok"}
```

### Шаги 2 и 3. Первые запуски Actions

На раннере с Python 3.12 те же три теста прошли за 0,07 с. В следующем коммите добавил сборку Docker-образа. Она запускается только после успешного `lint-test`. При сборке передаю `github.sha` в `APP_VERSION`, чтобы по ответу `/` было видно, из какого коммита собран образ.

![Первый успешный запуск lint-test](report/01-tests.png)

### Шаг 4. Почему упала проверка Trivy

В пакетах Debian из образа `python:3.8-slim` Trivy нашёл девять уязвимостей уровня CRITICAL. Например, в образе стоял `libssl3` версии `3.0.14-1~deb12u2`, а исправление CVE-2026-31789 вышло в `3.0.19-1~deb12u2`. Из-за настройки `exit-code: "1"` Trivy вернул код 1, и пайплайн остановился.

![Trivy на исходном образе](report/03-scan.png)

Поменял базовый образ на `python:3.12-slim`. В запуске № 4 проверка прошла с тем же порогом CRITICAL.

![Прогоны с исходным и новым образом](report/02-fixed.png)

### Шаги 5–7. От GHCR до localhost

В запуске № 5 опубликовал образ в GHCR с двумя тегами (полный SHA коммита и `latest`). Для этого в workflow дал токену `GITHUB_TOKEN` право `packages: write`. Пакет публичный, поэтому JCR смог скачать его без токена.

![Теги первой версии пакета](report/04-ghcr.png)

Для первого деплоя в Compose указал виртуальный репозиторий `docker`. Через него JCR забрал образ из `docker-ghcr`. После `pull` в `docker-ghcr-cache/kibuzzz/pipeline-lab/latest` появились манифест и слои. В ответе на `curl localhost:8080` получил тот же SHA, что и у коммита в GitHub Actions.

```console
$ docker compose -f docker-compose.deploy.yml pull
$ docker compose -f docker-compose.deploy.yml up -d
$ curl localhost:8080/health
{"status":"ok"}
$ curl localhost:8080
{"service":"demo-app","version":"ba4bd34e1991f16ebbec7fdafcdd92ba8256b7dc"}
$ docker compose -f docker-compose.deploy.yml ps
NAME       IMAGE                                               COMMAND                  SERVICE   CREATED         STATUS        PORTS
demo-app   localhost:8081/docker/kibuzzz/pipeline-lab:latest   "python -m flask --a…"   app       2 seconds ago   Up 1 second   127.0.0.1:8080->8000/tcp
```

## Занятие 2

### 1. Кэш pip и Docker

Для pip указал файл зависимостей `app/requirements-dev.txt`, по которому строится ключ кэша. Слои Docker сохраняю в кэше GitHub Actions.

Публикацию оставил отдельным шагом после Trivy. С параметром `load: true` образ остаётся на раннере, и его можно проверить до отправки в GHCR. Затем `docker push` публикует этот же образ со всеми тегами из `metadata-action`.

```yaml
      - uses: actions/setup-python@v5
        with:
          python-version: "3.12"
          cache: pip
          cache-dependency-path: app/requirements-dev.txt
```

```yaml
      - uses: docker/setup-buildx-action@v3
      - name: Build and load
        uses: docker/build-push-action@v6
        with:
          context: app
          load: true
          cache-from: type=gha
          cache-to: type=gha,mode=max
          build-args: APP_VERSION=${{ steps.version.outputs.value }}
          tags: ${{ steps.meta.outputs.tags }}
          labels: ${{ steps.meta.outputs.labels }}
```

| Прогон | Подготовка Buildx | Build and load | Trivy | Вся задача `docker` |
| --- | ---: | ---: | ---: | ---: |
| Первый | 8 с | 14 с | 7 с | 47 с |
| Изменён только README | 11 с | 6 с | 9 с | 48 с |

Для второго запуска поменял только README. Сборка заняла 6 секунд вместо 14. В логе у слоя `RUN pip install` стоит `CACHED`, так что устанавливать зависимости заново не пришлось. При этом вся задача `docker` заняла на секунду больше (48 с против 47 с). Например, подготовка Buildx и проверка Trivy вместе заняли 20 секунд вместо 15.

![Холодная сборка](report/05-cold.png)

![Сборка с прогретым кэшем](report/06-warm.png)

![Слои с отметкой CACHED в журнале BuildKit](report/07-new.png)

### 2. Версия из Git-тега

```yaml
on:
  push:
    branches: [main]
    tags: ["v*"]
```

```yaml
      - name: Resolve version
        id: version
        run: |
          version="$GITHUB_SHA"
          if [[ "$GITHUB_REF_TYPE" == tag ]]; then
            version="${GITHUB_REF_NAME#v}"
          fi
          echo "value=$version" >> "$GITHUB_OUTPUT"
      - name: Image tags
        id: meta
        uses: docker/metadata-action@v5
        with:
          images: ${{ env.IMAGE }}
          flavor: latest=false
          tags: |
            type=sha,format=long
            type=semver,pattern={{version}}
            type=raw,value=latest,enable=${{ github.ref == 'refs/heads/main' }}
```

Проверки прошли и в `main`, и по тегу `v0.1.0`. При отправке `v0.1.0` скрипт убрал начальную `v` и передал в `APP_VERSION` значение `0.1.0`. Эту же версию видно в GHCR и в ответе приложения.

На скриншоте есть и `latest`. Он остался от предыдущей сборки `main`. Чтобы обновлять его только в этой ветке, отключил автоматический `latest` через `flavor` и добавил условие в правило `raw`.

![Версия 0.1.0, SHA и latest в GHCR](report/08-tags.png)

```console
$ git tag v0.1.0
$ git push origin v0.1.0
$ docker pull --platform linux/amd64 localhost:8081/docker/kibuzzz/pipeline-lab:0.1.0
$ docker run -d --rm --name check-release --platform linux/amd64 -p 127.0.0.1:8080:8000 localhost:8081/docker/kibuzzz/pipeline-lab:0.1.0
$ curl localhost:8080
{"service":"demo-app","version":"0.1.0"}
```

### 3. Проверка уязвимостей уровня HIGH

Расширил проверку Trivy до `CRITICAL,HIGH` и получил 60 записей уровня HIGH. Критических уязвимостей в отчёте не было. Для большинства уязвимостей в этой ветке Debian ещё не было исправления. Например, у `bsdutils` для CVE-2026-76642 в столбце Status стоит `affected`, а Fixed Version пуст. Обновить пакет до исправленной версии в таком случае пока нельзя.

![Проверка полного списка HIGH](report/09-high.png)

С фильтром `ignore-unfixed` осталось 11 строк. Одна уязвимость может затрагивать несколько пакетов, поэтому в этих строках всего пять разных CVE и восемь пакетов.

| CVE | Пакеты | Установлено | Исправлено |
| --- | --- | --- | --- |
| CVE-2026-136270 | libc-bin, libc6 | 2.41-12+deb13u5 | 2.41-12+deb13u6 |
| CVE-2026-107494, CVE-2026-124709 | libssl3t64, openssl, openssl-provider-legacy | 3.5.9-1~deb13u1 | 3.5.10-1~deb13u1 |
| CVE-2026-124851 | libzstd1 | 1.5.7+dfsg-1 | 1.5.7+dfsg-1+deb13u1 |
| CVE-2026-150246 | login.defs, passwd | 1:4.17.4-2 | 1:4.17.5-0+deb13u1 |

![Фрагмент списка после фильтра](report/10-fixed.png)

Для всех восьми пакетов уже были исправления, поэтому добавил их обновление в Dockerfile. В `.trivyignore` оставил только комментарии. При сборке без кэша для этого шага нужен доступ к зеркалу Debian.

```dockerfile
FROM python:3.12-slim

RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --only-upgrade --no-install-recommends \
       libc-bin libc6 libssl3t64 libzstd1 login.defs openssl openssl-provider-legacy passwd \
    && rm -rf /var/lib/apt/lists/*
```

После обновления проверка `CRITICAL,HIGH` прошла. Уязвимости без исправлений по-прежнему есть в образе, но с `ignore-unfixed` они не блокируют публикацию. При смене базового образа стоит повторить проверку без фильтра и пересмотреть список пакетов в Dockerfile.

![Проверка после обновления пакетов](report/11-green.png)

### 4. Исправление broken.yml

1. GitHub не смог разобрать YAML. В строке 24 убрал лишний отступ перед шагом Ruff.
2. Docker отклонил имя `ghcr.io/Kibuzzz/DEMO-APP` из-за заглавных букв. Заменил его на `ghcr.io/kibuzzz/pipeline-lab`.
3. При `docker push` получил от GHCR `403 Forbidden`. Перед публикацией добавил вход через `docker/login-action@v3` с `GITHUB_TOKEN`.

Четвёртый запуск прошёл. Тестовый образ опубликовал с тегом `repaired-<SHA>`, чтобы сохранить `latest` основной сборки. После проверки удалил `broken.yml`, иначе каждая отправка в `main` запускала бы две сборки.

![Успешные lint-test и docker в broken.yml](report/12-repaired.png)

### 5. Smoke-тест опубликованного образа

После публикации `smoke` скачивает образ по тегу `sha-<хэш>`, сверяет его digest с результатом шага публикации и запускает контейнер. Пока Flask стартует, `curl` повторяет запрос к `/health`. Затем `jq` проверяет статус сервиса и версию приложения. Благодаря `pipefail` в Bash шаг падает при ошибке `curl`, даже если `tee` отработал успешно.

```yaml
  smoke:
    needs: docker
    runs-on: ubuntu-latest
    permissions:
      packages: read
    steps:
      - uses: docker/login-action@v3
        with:
          registry: ghcr.io
          username: ${{ github.actor }}
          password: ${{ secrets.GITHUB_TOKEN }}
      - name: Pull and run the published commit
        env:
          REF: ghcr.io/kibuzzz/pipeline-lab:sha-${{ github.sha }}
          DIGEST: ${{ needs.docker.outputs.digest }}
        run: |
          docker pull "$REF"
          docker image inspect "$REF" --format '{{json .RepoDigests}}' | grep -F "$DIGEST"
          docker run -d --name smoke -p 8000:8000 "$REF"
      - name: Check health and version
        env:
          EXPECTED: ${{ needs.docker.outputs.version }}
        run: |
          curl -fsS --retry 5 --retry-delay 1 --retry-all-errors \
            --max-time 5 http://localhost:8000/health | tee health.json
          jq -e '.status == "ok"' health.json
          curl -fsS http://localhost:8000/ | tee index.json
          jq -e --arg v "$EXPECTED" '.version == $v' index.json
        shell: bash
```

Временно настроил `/health` так, чтобы он возвращал HTTP 500 с тем же JSON `{"status":"ok"}`. Тест `test_health_is_ok` прошёл, потому что проверял только содержимое ответа. Ошибку поймал `smoke`. При первом запросе контейнер ещё запускался и соединение сбросилось. Следующие пять запросов вернули HTTP 500, после чего `curl` завершился с кодом 22.

![Отрицательная проверка HTTP 500](report/13-red.png)

Вернул HTTP 200 и добавил в `test_health_is_ok` проверку `response.status_code == 200`. В следующем запуске прошли и pytest, и `smoke`.

![Положительная проверка с ответами /health и /](report/14-smoke.png)

### 6. Перенос образа из staging в release

В `scripts/repositories.yaml` добавил репозитории `docker-staging-local` и `docker-release-local`. Для проверки взял тег `0.1.0`. У `latest` в поле `version` был бы SHA коммита из `main`.

Скрипт `scripts/promote.sh` скачивает образ через виртуальный репозиторий, отправляет его в staging и снова скачивает уже оттуда. Внутри контейнера тестовый клиент Flask проверяет ответы `/health` и `/`. Если обе проверки прошли, скрипт копирует образ в release.

```bash
jf rt docker-promote pipeline-lab docker-staging-local docker-release-local \
  --source-tag=0.1.0 --target-tag=0.1.0 --copy=true
jf rt s "docker-release-local/pipeline-lab/0.1.0/*" --include="path" | jq -r '.[].path'
```

С параметром `--source-tag=0.1.0` в release попала только версия `0.1.0`. Благодаря `--copy=true` она осталась и в staging. В release команда `jf rt s` нашла 10 файлов, включая `manifest.json`.

```text
16:40:43 [Info] Promoted image pipeline-lab to: docker-release-local repository.
16:40:43 [Info] Found 10 artifacts.
docker-release-local/pipeline-lab/0.1.0/sha256__a943973cd129f6790a9f98674b0b5c35619915153382157946341e79fd8dc1d3
docker-release-local/pipeline-lab/0.1.0/sha256__40748add9f4f6f944f334cbfc286590d6e93f60fb06f6ee7ffa1b894080ad861
docker-release-local/pipeline-lab/0.1.0/sha256__aaf1dbe7e6ec6a0b1ee1a0a844f99d47191f92ce1562baae434c3cbf22849958
docker-release-local/pipeline-lab/0.1.0/sha256__286d8c291daa64125703b22c3d009462bcae0b630eaa16ad5b934502c4917233
docker-release-local/pipeline-lab/0.1.0/sha256__a02141ccd07ebacc3c9d05efcfb0297d680736b986baf6231855c65efd1df82e
docker-release-local/pipeline-lab/0.1.0/sha256__a5e6aa7a201f9b00f2c97a78926726278640879a0680506d8b6a5685374d858c
docker-release-local/pipeline-lab/0.1.0/manifest.json
docker-release-local/pipeline-lab/0.1.0/sha256__10908b5f27f1576ec59b64fe50e8f30a822c0af20a9750de88cc63263f82a196
docker-release-local/pipeline-lab/0.1.0/sha256__e3e428093f5e80791498526d73a46eabf0e69575dc10897cf47aa99120e41712
docker-release-local/pipeline-lab/0.1.0/sha256__30cf67d7101c07c55eef20970bc403fbde5f8600c2c4c38b4881a2da4fffb0b6
localhost:8081/docker/kibuzzz/pipeline-lab:0.1.0 sha256:3f0df8295ef97f07cdd53cba10177e6822aa69267f332afade4fcec68b45eb18
localhost:8081/docker-staging-local/pipeline-lab:0.1.0 sha256:3f0df8295ef97f07cdd53cba10177e6822aa69267f332afade4fcec68b45eb18
localhost:8081/docker-release-local/pipeline-lab:0.1.0 sha256:3f0df8295ef97f07cdd53cba10177e6822aa69267f332afade4fcec68b45eb18
```

В последних трёх строках видно, что у исходного образа и обеих копий одинаковый ID. При обычном `docker push` в release можно по ошибке отправить другую локальную сборку. При promotion JCR копирует уже проверенный образ из staging. Права на загрузку в staging и на выпуск в release можно выдать отдельно.

Для деплоя в `docker-compose.deploy.yml` оставил только `docker-release-local`. Переменная `APP_VERSION` в Compose выбирает тег. Само приложение берёт версию из образа, поэтому по ответу `/` можно проверить, что запустился нужный релиз.

```yaml
name: pipeline-deploy
services:
  app:
    image: localhost:8081/docker-release-local/pipeline-lab:${APP_VERSION:-1.0.1}
    platform: linux/amd64
    container_name: demo-app
    ports:
      - "127.0.0.1:8080:8000"
    restart: unless-stopped
```

```console
$ scripts/deploy.sh 0.1.0
{"status":"ok"}
{"service":"demo-app","version":"0.1.0"}
NAME       IMAGE                                                    STATUS
demo-app   localhost:8081/docker-release-local/pipeline-lab:0.1.0   Up 1 second
Deploy 0.1.0: 2 s
```

### 7. Откат на предыдущую версию

В версии `0.2.0` добавил поле `health_url` в ответ `/`. После отката поле исчезло, а в `version` снова появилась строка `0.1.0`. Для этого хватило одного вызова `scripts/deploy.sh`. Скрипт скачал старый образ из release, запустил его через `up -d --no-build --pull never` и проверил оба адреса.

```console
$ curl localhost:8080
{"health_url":"/health","service":"demo-app","version":"0.2.0"}
$ scripts/deploy.sh 0.1.0
{"status":"ok"}
{"service":"demo-app","version":"0.1.0"}
NAME       IMAGE                                                    STATUS
demo-app   localhost:8081/docker-release-local/pipeline-lab:0.1.0   Up 1 second
Deploy 0.1.0: 4 s
$ curl localhost:8080
{"service":"demo-app","version":"0.1.0"}
```

1. От создания тега `v0.2.0` до ответа запущенного сервиса прошла **101 секунда**. В это время вошли ожидание сборки в GitHub Actions, загрузка образа, проверка в staging и копирование в release. Сам деплой занял 3 секунды. На откат с проверкой обоих адресов ушло **4 секунды**. Замеры сохранил в `report/full-0.2.0.txt` и `report/rollback-0.1.0.txt`.
2. Без готового образа пришлось бы вернуть код версии `0.1.0` на сервер и собрать его заново. За это время могли измениться базовый образ или версии зависимостей, и сборка отличалась бы от первоначальной.
3. После следующей успешной публикации из `main` тег `latest` уже указывает на новую сборку. Для отката я использовал `0.1.0`. Тег с номером версии или SHA подходит, пока его не перезаписывают. Если теги могут меняться, образ можно выбрать по digest.

### 8. Полный цикл выпуска

Для каждой версии сначала дождался успешного запуска на `main`, затем отправил Git-тег. В GitHub Actions прошли тесты, сборка, проверка Trivy, публикация в GHCR и smoke-тест. Для развёртывания на стенде хватило двух скриптов `scripts/promote.sh` и `scripts/deploy.sh`. Собирать образ на месте не пришлось.

От создания тега до конца проверки сервиса прошло 112 секунд для `1.0.0` и 150 секунд для `1.0.1`. Сам деплой в обоих случаях занял 4 секунды. Журналы лежат в `report/`.

| Версия | Запуск в main | Запуск по тегу | Журнал выпуска | Кэш, staging и release |
| --- | --- | --- | --- | --- |
| 1.0.0 | № 23 | № 24 (`v1.0.0`) | `full-1.0.0.txt` | `check-1.0.0.txt` |
| 1.0.1 | № 25 | № 26 (`v1.0.1`) | `full-1.0.1.txt` | `check-1.0.1.txt` |

В обоих файлах `check-*.txt` виден путь к манифесту в кэше JCR. Для каждой версии сверил SHA-256 файла `manifest.json` в staging и release. Контрольные суммы совпали. Ниже привёл вывод `docker compose -f docker-compose.deploy.yml ps` и ответы на запросы к `/health` и `/`.

```text
localhost:8081/docker-release-local/pipeline-lab:1.0.0
NAME       IMAGE                                                    STATUS
demo-app   localhost:8081/docker-release-local/pipeline-lab:1.0.0   Up 1 second
{"status":"ok"}
{"health_url":"/health","service":"demo-app","version":"1.0.0"}

localhost:8081/docker-release-local/pipeline-lab:1.0.1
NAME       IMAGE                                                    STATUS
demo-app   localhost:8081/docker-release-local/pipeline-lab:1.0.1   Up 1 second
{"status":"ok"}
{"health_url":"/health","service":"demo-app","version":"1.0.1"}
```

![Версии в GHCR](report/20-packages.png)

#### Чек-лист

- [x] Удалил `broken.yml`. В `.github/workflows` остался только `ci.yml`. Красный статус на скриншоте относится к проверке HTTP 500 из задания 5.

![Содержимое каталога workflows](report/15-workflows.png)

- [x] В `.trivyignore` объяснил, почему список исключений пуст и когда пересмотреть обновления.

![Содержимое .trivyignore](report/16-ignore.png)

- [x] Проверки прошли и в `main`, и по тегам `v1.0.0` и `v1.0.1`.

![Прогоны релизных коммитов и тегов](report/17-runs.png)

- [x] Compose получает образ только из `docker-release-local`.

![Источник образа в Compose](report/18-deploy.png)

- [x] Откат с `1.0.1` на `1.0.0` занял 4 секунды при лимите в минуту. Пока контейнер запускался, `curl` получил пустой ответ. При повторном запросе `/health` вернул `{"status":"ok"}`, а `/` показал версию `1.0.0`. После проверки снова запустил `1.0.1`. Логи обоих запусков сохранил в `report/rollback-1.0.0.txt` и `report/restore-1.0.1.txt`.

![Журнал отката с ответами сервиса и временем](report/19-rollback.png)

## Как повторить запуск

Понадобятся Docker с Compose, Bash, jq, curl, OpenSSL, Git, Python 3.10+ и JFrog CLI. Образ собран для linux/amd64. На Mac с Apple Silicon нужна поддержка запуска amd64 в Docker Desktop.

### Локальный реестр

Перед запуском проверьте, что порты 8081 и 8082 свободны для JCR, а порт 8080 свободен для приложения. Команды запускайте из корня репозитория.

```bash
umask 077
mkdir -p jcr-keys
test -s jcr-keys/master.key || openssl rand -hex 32 > jcr-keys/master.key
test -e .env || printf 'DB_PASSWORD=%s\n' "$(openssl rand -hex 24)" > .env
docker compose up -d
docker compose ps
```

Откройте `http://localhost:8082`, пройдите первоначальную настройку JCR и укажите `http://localhost:8081` в поле Base URL. Если имя администратора отличается от `admin`, замените его в первой команде. Пароль запросит `curl`.

```bash
export JCR_USER=admin
curl -fu "$JCR_USER" -X PATCH http://localhost:8081/artifactory/api/system/configuration \
  -H 'Content-Type: application/yaml' --data-binary @scripts/repositories.yaml
jf c add pipeline --url=http://localhost:8082
jf c use pipeline
jf rt ping
docker login localhost:8081
```

### Выпуск и откат

Для выпуска из своего репозитория замените `kibuzzz` в `.github/workflows/ci.yml` и `scripts/promote.sh` на имя своего аккаунта строчными буквами. После успешной сборки в `main` отправьте тег вида `vX.Y.Z` и дождитесь, пока пройдёт smoke-тест. Проверьте, что JCR может скачать пакет из GHCR.

Чтобы проверить откат на готовых образах, выполните команды ниже. Если обе версии уже есть в release, начните с третьей команды.

```bash
scripts/promote.sh 1.0.0
scripts/promote.sh 1.0.1
scripts/deploy.sh 1.0.1
scripts/deploy.sh 1.0.0
scripts/deploy.sh 1.0.1
```
