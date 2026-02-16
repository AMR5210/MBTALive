FROM python:3.11-slim AS build
WORKDIR /src
COPY requirements.txt .
RUN pip install --no-cache-dir --prefix=/install -r requirements.txt

FROM python:3.11-slim
COPY --from=build /install /usr/local
WORKDIR /app
COPY app ./app
RUN useradd -r -u 1000 appuser
USER appuser
EXPOSE 8080
ENTRYPOINT ["python", "-m", "app.main"]
