# От коммита до деплоя

Семинар наставника, ДЗ 3, модуль 2.

Сервис Flask проходит проверку и сборку в GitHub Actions. Версии 1.0.0 и 1.0.1 доставлены через JFrog Container Registry. Откат на 1.0.0 занял 4 секунды.

[Занятие 1](#занятие-1-сборка-сканирование-и-первый-деплой) · [Занятие 2](#занятие-2) · [Чек-лист](#чек-лист) · [Запуск](#как-повторить-запуск)

[Условие и исходное приложение](https://github.com/vladoky/pipeline-lab-students/tree/8adaaf6cbeb72d23182ede94c5d76e1f943392f4) · [Прогоны Actions](https://github.com/Kibuzzz/pipeline-lab/actions) · [Образы GHCR](https://github.com/users/Kibuzzz/packages/container/package/pipeline-lab) · [Итоговый workflow](.github/workflows/ci.yml)

## Занятие 1. Сборка, сканирование и первый деплой

### Шаги 0 и 1. Подготовка и локальная проверка

Первый коммит содержит приложение Flask, его тесты и отдельный стенд JCR с PostgreSQL. Пароль базы и ключ реестра создаются локально. Порты опубликованы только на loopback.

![Репозиторий после первого push](report/00-init.png)

```bash
python3 -m venv venv
. venv/bin/activate
pip install -r app/requirements-dev.txt
ruff check app
pytest app/tests -v
python -m flask --app app/app.py run --port 8000
```

Ruff не нашёл нарушений. Локально три теста прошли за 0,17 с. Такой запуск позволяет проверить код до отправки и отделить ошибки приложения от ошибок окружения раннера.

```console
$ curl localhost:8000
{"service":"demo-app","version":"dev"}
$ curl localhost:8000/health
{"status":"ok"}
```

### Шаги 2 и 3. Первые запуски Actions

В [первом прогоне](https://github.com/Kibuzzz/pipeline-lab/actions/runs/50303539862/job/155163352408) на Python 3.12 прошли три теста за 0,07 с. В [следующем прогоне](https://github.com/Kibuzzz/pipeline-lab/actions/runs/50303540515) сборка стартовала после успешного `lint-test`. Значение `github.sha` через аргумент сборки попадает в переменную `APP_VERSION`. Это позволяет сравнить ответ приложения с конкретной ревизией.

![Первый успешный запуск lint-test](report/01-tests.png)

### Шаг 4. Почему остановилась сборка

В [журнале Trivy](https://github.com/Kibuzzz/pipeline-lab/actions/runs/50303543574/job/155163535356) для Debian в образе `python:3.8-slim` было девять находок CRITICAL. Например, для `libssl3` с CVE-2026-31789 установлена версия `3.0.14-1~deb12u2`, исправление есть в `3.0.19-1~deb12u2`. Параметр `exit-code: "1"` остановил джобу до публикации.

![Trivy на исходном образе](report/03-scan.png)

После замены базового образа на `python:3.12-slim` [прогон № 4](https://github.com/Kibuzzz/pipeline-lab/actions/runs/50304470558) прошёл с тем же порогом CRITICAL.

![Прогоны с исходным и новым образом](report/02-fixed.png)

### Шаги 5–7. От GHCR до localhost

[Прогон № 5](https://github.com/Kibuzzz/pipeline-lab/actions/runs/50305632617) опубликовал один образ под полным SHA и `latest`. Для записи в GHCR раннер получил временный `GITHUB_TOKEN` с правом `packages: write`. Для чтения публичного пакета через JCR хватило анонимного доступа к GHCR.

![Теги первой версии пакета](report/04-ghcr.png)

Виртуальный репозиторий `docker` обращается к `docker-ghcr`. После загрузки образа в `docker-ghcr-cache/kibuzzz/pipeline-lab/latest` появились манифест и слои. [Первоначальный файл Compose](https://github.com/Kibuzzz/pipeline-lab/blob/ba4bd34e1991f16ebbec7fdafcdd92ba8256b7dc/docker-compose.deploy.yml) использовал этот виртуальный репозиторий. Ответ сервиса совпал с SHA коммита публикации.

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

Ключ кэша pip зависит от `app/requirements-dev.txt`. Buildx использует хранилище GitHub Actions для слоёв образа. Параметр `load: true` оставляет образ на раннере. После проверки Trivy цикл `docker push` отправляет именно проверенный образ под каждым тегом из metadata-action. Вторая сборка перед публикацией не требуется.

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

| Прогон | Подготовка Buildx | Build and load | Trivy | Вся джоба docker |
| --- | ---: | ---: | ---: | ---: |
| [Первый](https://github.com/Kibuzzz/pipeline-lab/actions/runs/50305990105/job/155171895056) | 8 с | 14 с | 7 с | 47 с |
| [Изменён только README](https://github.com/Kibuzzz/pipeline-lab/actions/runs/50306294496/job/155172977263) | 11 с | 6 с | 9 с | 48 с |

Сборка ускорилась на 8 секунд за счёт повторного использования слоёв, в том числе `RUN pip install` с пометкой `CACHED`. Полная джоба оказалась на секунду дольше. Часть выигрыша ушла на подготовку Buildx и проверку Trivy. По двум запускам нельзя оценить среднее ускорение всей цепочки.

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

Для Git-тега `v0.1.0` удаляется префикс `v`, поэтому версия приложения и тег в реестре совпадают. В задании одновременно упоминаются `latest` у релиза и ограничение `latest` веткой main. Приоритет отдан явному правилу для ветки. Автоматический `latest` отключён через `flavor`, а правило `raw` обновляет его только на main. Вместе с релизом в пакете остаётся `latest` от предыдущего запуска main.

[Запуск main](https://github.com/Kibuzzz/pipeline-lab/actions/runs/50306420377) и [запуск по тегу](https://github.com/Kibuzzz/pipeline-lab/actions/runs/50306666476) завершились успешно.

![Версия 0.1.0, SHA и latest в GHCR](report/08-tags.png)

```console
$ git tag v0.1.0
$ git push origin v0.1.0
$ docker pull --platform linux/amd64 localhost:8081/docker/kibuzzz/pipeline-lab:0.1.0
$ docker run -d --rm --name check-release --platform linux/amd64 -p 127.0.0.1:8080:8000 localhost:8081/docker/kibuzzz/pipeline-lab:0.1.0
$ curl localhost:8080
{"service":"demo-app","version":"0.1.0"}
```

### 3. HIGH и выбор исправления

[Первый отчёт](https://github.com/Kibuzzz/pipeline-lab/actions/runs/50306673592/job/155174282201) по Debian показал 60 HIGH и 0 CRITICAL. У большинства находок нет версии исправления в текущей ветке дистрибутива. Например, у `bsdutils` для CVE-2026-76642 стоит `affected`, а столбец Fixed Version пуст. Обновление из этих репозиториев пока не устранит такую проблему.

![Проверка полного списка HIGH](report/09-high.png)

[После фильтра ignore-unfixed](https://github.com/Kibuzzz/pipeline-lab/actions/runs/50306859602/job/155174882506) остались 11 сочетаний «пакет и CVE». Пять различных CVE затрагивали восемь пакетов.

| CVE | Пакеты | Установлено | Исправлено |
| --- | --- | --- | --- |
| CVE-2026-136270 | libc-bin, libc6 | 2.41-12+deb13u5 | 2.41-12+deb13u6 |
| CVE-2026-107494, CVE-2026-124709 | libssl3t64, openssl, openssl-provider-legacy | 3.5.9-1~deb13u1 | 3.5.10-1~deb13u1 |
| CVE-2026-124851 | libzstd1 | 1.5.7+dfsg-1 | 1.5.7+dfsg-1+deb13u1 |
| CVE-2026-150246 | login.defs, passwd | 1:4.17.4-2 | 1:4.17.5-0+deb13u1 |

![Фрагмент списка после фильтра](report/10-fixed.png)

Для этих библиотек уже выпущены обновления. Установка только затронутых пакетов уменьшает число изменений, но при сборке без кэша требуется доступ к зеркалу Debian. Список обновлений стоит пересмотреть при смене базового образа. В [файле исключений](.trivyignore) оставлены только комментарии.

```dockerfile
FROM python:3.12-slim

RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --only-upgrade --no-install-recommends \
       libc-bin libc6 libssl3t64 libzstd1 login.defs openssl openssl-provider-legacy passwd \
    && rm -rf /var/lib/apt/lists/*
```

[Проверка после обновления](https://github.com/Kibuzzz/pipeline-lab/actions/runs/50307161413) прошла. Фильтр исключает из решения о публикации находки без исправлений. Их риск остаётся, поэтому полный список нужно проверять повторно.

![Проверка после обновления пакетов](report/11-green.png)

### 4. Исправление broken.yml

1. [Строка 24](https://github.com/Kibuzzz/pipeline-lab/actions/runs/50307167812) содержала лишний отступ перед шагом Ruff. Выровнял его с остальными элементами `steps`.
2. [Docker отклонил имя](https://github.com/Kibuzzz/pipeline-lab/actions/runs/50307251775/job/155176251592) `ghcr.io/Kibuzzz/DEMO-APP`. Исправил путь на `ghcr.io/kibuzzz/pipeline-lab`.
3. [При отправке образа](https://github.com/Kibuzzz/pipeline-lab/actions/runs/50307428027/job/155176866465) GHCR вернул `403 Forbidden` на запрос анонимного токена. Добавил перед push шаг `docker/login-action@v3` с `GITHUB_TOKEN` и опубликовал тестовую сборку под отдельным тегом `repaired-<SHA>`, чтобы не перезаписывать `latest` основной сборки.

[Четвёртый запуск](https://github.com/Kibuzzz/pipeline-lab/actions/runs/50307624706) завершился успешно. После этого [удалил broken.yml](https://github.com/Kibuzzz/pipeline-lab/commit/843dd08c3cf4ef608195ff80aaa07e82e5ddd276), чтобы не запускать сборку дважды.

![Успешные lint-test и docker в broken.yml](report/12-repaired.png)

### 5. Smoke-тест опубликованного образа

Джоба `smoke` получает версию и digest из `docker`, загружает образ по полному SHA и сверяет его digest. Для проверки готовности предусмотрены повторы. В режиме `shell: bash` раннер использует `pipefail`, поэтому ошибка `curl` не теряется при записи ответа через `tee`. Команда `jq -e` проверяет значения полей JSON.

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

В [отрицательном тесте](https://github.com/Kibuzzz/pipeline-lab/actions/runs/50307872019/job/155178888020) обработчик `/health` возвращал прежнее тело `{"status":"ok"}` и HTTP 500. Исходный pytest проверял только JSON, поэтому сборка дошла до smoke. После первого сброса соединения при старте контейнера пять попыток получили HTTP 500. Шаг завершился с кодом 22.

![Отрицательная проверка HTTP 500](report/13-red.png)

После восстановления HTTP 200 в [повторном запуске](https://github.com/Kibuzzz/pipeline-lab/actions/runs/50308362187/job/155180834215) прошли обе проверки. В pytest теперь есть отдельная проверка кода ответа `/health`.

![Положительная проверка с ответами /health и /](report/14-smoke.png)

### 6. Перенос образа из staging в release

В [конфигурации JCR](scripts/repositories.yaml) созданы два локальных репозитория Docker. Скрипт [promote.sh](scripts/promote.sh) запрашивает точную версию через виртуальный репозиторий, отправляет её в staging и проверяет ответы приложения внутри полученного образа. Я использовал `0.1.0` вместо изменяемого `latest`, поскольку только релизный образ содержит версию `0.1.0` в ответе.

```bash
jf rt docker-promote pipeline-lab docker-staging-local docker-release-local \
  --source-tag=0.1.0 --target-tag=0.1.0 --copy=true
jf rt s "docker-release-local/pipeline-lab/0.1.0/*" --include="path" | jq -r '.[].path'
```

Аргументы указывают имя образа, исходный репозиторий и целевой репозиторий. Параметр `--source-tag` ограничивает операцию одной версией. С `--copy=true` исходная копия остаётся доступной в staging.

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

Во всех трёх точках совпал ID образа. При прямом push в release разработчик может отправить иную локальную сборку. Promotion копирует уже проверенные артефакты на стороне JCR и позволяет разделить права на загрузку в staging и выпуск в release.

[Файл деплоя](docker-compose.deploy.yml) использует только `docker-release-local`. Для выбора релиза скрипт задаёт переменную `APP_VERSION` перед вызовом Compose. Внутри контейнера версия задана при сборке, поэтому проверка ответа действительно проверяет содержимое образа.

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

В [версии 0.2.0](https://github.com/Kibuzzz/pipeline-lab/actions/runs/50308642813) появилось поле `health_url`. После проверки новой версии вернул `0.1.0` из release тем же скриптом. Он выполняет `pull`, затем `up -d --no-build --pull never` и опрашивает оба адреса. Между проверками код и Dockerfile не менялись.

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

1. По локальным часам от создания тега до конца проверки новой версии прошла **101 секунда**. В это время вошли ожидание GitHub Actions, получение образа, проверка, promotion и запуск. На сам деплой ушло 3 секунды. Откат занял **4 секунды**, включая проверку обоих ответов. [Журнал выпуска](report/full-0.2.0.txt) и [журнал отката](report/rollback-0.1.0.txt) содержат фактические ответы.
2. При сборке на сервере пришлось бы вернуть исходный код и ждать повторной установки зависимостей. Изменения базового образа или пакетов могли бы привести к другому результату даже с прежним кодом.
3. `latest` меняет цель с каждым обновлением main. Для отката нужна сохранённая версия. Тег SHA или SemVer годится, пока его не перезаписывают. Самую строгую привязку даёт digest манифеста. В этой работе для отката использовались сохранённые версии в release.

### 8. Полный цикл выпуска

Сначала прошли проверки на main, затем для каждой версии был отправлен отдельный Git-тег. На раннере выполнились lint, pytest, сборка, Trivy, отправка в GHCR и smoke. Локально скрипты получили релиз через JCR, проверили его в staging и скопировали в release. Ручной сборки на машине деплоя не было.

| Версия | Ветка | Тег | Журнал выпуска | Кэш, staging и release |
| --- | --- | --- | --- | --- |
| 1.0.0 | [main](https://github.com/Kibuzzz/pipeline-lab/actions/runs/50308938506) | [v1.0.0](https://github.com/Kibuzzz/pipeline-lab/actions/runs/50309265359) | [Лог](report/full-1.0.0.txt) | [Проверка](report/check-1.0.0.txt) |
| 1.0.1 | [main](https://github.com/Kibuzzz/pipeline-lab/actions/runs/50309583601) | [v1.0.1](https://github.com/Kibuzzz/pipeline-lab/actions/runs/50309841974) | [Лог](report/full-1.0.1.txt) | [Проверка](report/check-1.0.1.txt) |

Для обеих версий в журнале проверки видны путь к манифесту в кэше и совпадающие SHA-256 манифестов staging и release. В ответе сервиса изменилось поле `version`. Статус контейнера проверялся командой `docker compose -f docker-compose.deploy.yml ps`, а ответы получены от `localhost:8080/health` и `localhost:8080/`.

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

- [x] В `.github/workflows` остался один файл `ci.yml`. Красный статус в истории файла относится к проверке HTTP 500 из задания 5. Исправление обработчика вошло в следующий коммит приложения.

![Содержимое каталога workflows](report/15-workflows.png)

- [x] В `.trivyignore` указано, почему нет исключений и когда пересмотреть обновления.

![Содержимое .trivyignore](report/16-ignore.png)

- [x] Зелёные запуски на main и по тегам.

![Прогоны релизных коммитов и тегов](report/17-runs.png)

- [x] Compose получает образ только из `docker-release-local`.

![Источник образа в Compose](report/18-deploy.png)

- [x] Возврат с 1.0.1 на 1.0.0 уложился в минуту. Скрипт выполнил pull, запуск и проверку версии за 4 секунды. Первый запрос во время запуска контейнера вернул пустой ответ. При повторе сервис вернул ожидаемый JSON. После [отката](report/rollback-1.0.0.txt) снова [запущена 1.0.1](report/restore-1.0.1.txt).

![Журнал отката с ответами сервиса и временем](report/19-rollback.png)

## Как повторить запуск

Понадобятся Docker с Compose, Bash, jq, curl, OpenSSL, Git, Python 3.10+ и JFrog CLI. Образ собран для linux/amd64. На Mac с Apple Silicon нужна поддержка запуска amd64 в Docker Desktop.

### Локальный реестр

Порты 8081 и 8082 нужны JCR, порт 8080 нужен приложению. Из корня репозитория один раз создайте локальные секреты и поднимите стенд.

```bash
umask 077
mkdir -p jcr-keys
test -s jcr-keys/master.key || openssl rand -hex 32 > jcr-keys/master.key
test -e .env || printf 'DB_PASSWORD=%s\n' "$(openssl rand -hex 24)" > .env
docker compose up -d
docker compose ps
```

Когда JCR будет готов, откройте [локальную панель](http://localhost:8082), завершите мастер первого входа и задайте Base URL `http://localhost:8081`. Для новой установки укажите имя администратора в `JCR_USER`. curl запросит пароль интерактивно.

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

Перед выпуском из своей копии замените `kibuzzz` в путях GHCR и в скрипте promotion на имя своего аккаунта в нижнем регистре. После успешного запуска на main отправьте новый тег формата `vX.Y.Z`. Дождитесь зелёного smoke-теста на теге. При первой публикации проверьте доступность пакета для чтения из JCR.

Для первого развёртывания уже опубликованных версий на новом стенде выполните команды ниже. Если версии уже есть в release, пропустите обе команды promotion.

```bash
scripts/promote.sh 1.0.0
scripts/promote.sh 1.0.1
scripts/deploy.sh 1.0.1
scripts/deploy.sh 1.0.0
scripts/deploy.sh 1.0.1
```
