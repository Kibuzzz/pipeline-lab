# pipeline-lab

Учебное приложение на Flask для семинара наставника. Исходные материалы и условия опубликованы в [репозитории преподавателя](https://github.com/vladoky/pipeline-lab-students/tree/8adaaf6cbeb72d23182ede94c5d76e1f943392f4).

## Локальная проверка

```bash
python3 -m venv venv
. venv/bin/activate
pip install -r app/requirements-dev.txt
ruff check app
pytest app/tests -v
python -m flask --app app/app.py run --port 8000
```

Проверка локального сервера в другом терминале

```bash
curl -fsS localhost:8000/health
curl -fsS localhost:8000/
```
