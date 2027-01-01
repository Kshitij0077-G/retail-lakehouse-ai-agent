# Retail Lakehouse AI Agent

End-to-end retail data engineering project with a local lakehouse pipeline and an AI agent for asking questions on Gold layer data.

The pipeline loads retail CSV files into PostgreSQL, writes Bronze 【entity-Delta¦canonical_name=Delta】 tables to RustFS object storage, transforms data with dbt and DuckDB into Silver and Gold layers, orchestrates dbt jobs with Apache Airflow, and answers business or ETL questions through a Streamlit chat app.

For daily local use on Windows, the project includes a launcher menu to start the full pipeline, open DuckDB UI for verification, and stop all project services cleanly.

## Architecture

![Retail Lakehouse AI Agent Data Architecture](docs/screenshots/data-architecture.png)

```text
CSV files
  -> PostgreSQL source database
  -> Bronze Delta tables in RustFS
  -> dbt Silver Technical models
  -> dbt Silver Business model
  -> dbt Gold ephemeral models
  -> Gold dimension snapshots and fact_orders
  -> AI agent
  -> Streamlit chat UI
```

## Tech Stack

| Area | Tool |
|---|---|
| Language | Python |
| Package manager | uv |
| Source database | PostgreSQL 17 |
| Object storage | RustFS, S3 compatible |
| Bronze format | 【entity-Delta¦canonical_name=Delta】 Lake |
| Transformation | dbt |
| Analytical engine | DuckDB |
| Orchestration | Apache Airflow |
| AI agent | LangGraph based agent with keyword routing |
| Default LLM | Google Gemini |
| Local LLM option | Ollama with Llama 3.1 8B |
| Chat UI | Streamlit |
| Verification UI | DuckDB UI |
| Local services | Docker Compose |
| Windows launcher | Batch file and PowerShell |

## Data Layers

| Layer | Purpose |
|---|---|
| Raw | CSV files for customers, employees, order items, orders, products, and stores |
| Source | Retail tables loaded into PostgreSQL |
| Bronze | 【entity-Delta¦canonical_name=Delta】 tables written to RustFS bucket |
| Silver Technical | Cleaned and typed dbt models |
| Silver Business | Joined business model, including obt_b |
| Gold | Dimension snapshots and fact_orders for reporting and AI questions |

Gold dimension snapshots include dim_orders, dim_employees, and dim_products. The main Gold fact model is fact_orders.

## Project Structure

```text
retail-lakehouse-ai-agent/
|-- airflow/
|   |-- dags/
|   |   `-- orchestrate.py
|   |-- Dockerfile
|   `-- docker-compose.yaml
|-- data/
|   `-- raw/
|-- dbt/
|   `-- retail_lakehouse/
|-- docs/
|   `-- screenshots/
|-- scripts/
|       `-- project_launcher.ps1
|-- src/
|   `-- retail_lakehouse/
|       |-- agent/
|       `-- ingestion/
|-- app.py
|-- compose.yaml
|-- project_launcher.bat
|-- pyproject.toml
|-- uv.lock
|-- .env.example
`-- README.md
```

## Prerequisites

Install these tools before running the project:

- Git
- Docker Desktop
- uv
- Python 3.13 or newer, as supported by pyproject.toml
- Gemini API key for default provider, or Ollama for fully local provider
- DuckDB CLI, optional, for DuckDB UI verification from launcher
- Windows PowerShell, required only for project launcher

Ollama is optional. Gemini is the default provider because it is faster on a normal laptop CPU.

## Setup

Clone the repository and enter project folder:

```powershell
git clone https://github.com/Kshitij0077-G/retail-lakehouse-ai-agent.git
cd retail-lakehouse-ai-agent
```

Install Python dependencies:

```powershell
uv sync
```

Create local environment file:

```powershell
Copy-Item .env.example .env
```

Open `.env` and replace placeholder values:

```text
POSTGRES_PASSWORD=change_me
RUSTFS_ACCESS_KEY=change_me
RUSTFS_SECRET_KEY=change_me
GOOGLE_API_KEY=
GEMINI_API_KEY=
```

Do not commit `.env`. It is already ignored by Git.

Default provider settings:

```text
LLM_PROVIDER=gemini
GEMINI_MODEL=gemini-3.5-flash-lite
OLLAMA_MODEL=llama3.1:8b
OLLAMA_BASE_URL=http://127.0.0.1:11434
```

## Quick Start: Project Launcher

Use launcher for normal daily run on Windows. Manual runbook is kept below for fallback and debugging.

### First-time data load

Run this only once after fresh clone, or when source CSV data must be loaded again into PostgreSQL:

```powershell
docker compose up -d
docker compose ps
uv run python src/retail_lakehouse/ingestion/load_source_data.py
```

Wait until PostgreSQL container is healthy before running load_source_data.py.

After first-time data load, use launcher for Start and Stop. Launcher Start runs Bronze incremental load automatically, but it does not replace first-time CSV load into PostgreSQL.

### Launcher menu

Double-click this file from project root:

```text
project_launcher.bat
```

Or run from PowerShell:

```powershell
.\project_launcher.bat
```

Menu options:

| Option | Action |
|---|---|
| 1 | Start Project |
| 2 | Stop Project |
| 3 | Open DuckDB UI |
| 4 | Exit |

### Option 1: Start Project

Start Project runs 9 tracked steps with progress and SUCCESS or FAILED summary:

1. Check Docker Desktop engine
2. Start PostgreSQL and RustFS
3. Wait for PostgreSQL and RustFS ready
4. Run Bronze incremental load
5. Start Airflow services
6. Wait for Airflow healthy
7. Unpause and trigger orchestrate DAG
8. Wait for DAG completion
9. Start Streamlit and open browser pages

After START COMPLETED, write prompt manually in Streamlit.

Example verification prompt:

```text
What is the total revenue for Electronics category?
```

Expected answer is around:

```text
33645981.69
```

Streamlit opens in a dedicated project browser window. Airflow opens in normal browser at http://localhost:8080.

### Option 3: Open DuckDB UI

Use DuckDB UI for manual SQL verification of Gold layer data.

DuckDB UI opens at:

```text
http://localhost:4213
```

Important: DuckDB UI can lock dev.duckdb. Close DuckDB UI before asking next Streamlit prompt. If Streamlit query fails due to DuckDB lock, close DuckDB terminal or stop project from launcher and start again.

### Option 2: Stop Project

Stop Project runs 7 tracked steps with progress and SUCCESS or FAILED summary:

1. Stop Streamlit
2. Stop DuckDB UI
3. Stop Airflow services
4. Stop PostgreSQL and RustFS
5. Verify project ports closed
6. Close Streamlit and DuckDB terminals
7. Close Streamlit and DuckDB browser window

Stop preserves Docker volumes and data. It does not delete PostgreSQL or RustFS data.

Dedicated Streamlit and DuckDB browser window closes automatically. Personal browser tabs stay open. Airflow tab opened in normal browser may remain open and can be closed manually.

## Manual Runbook

Use manual runbook for fallback, debugging, or non-Windows setup.

Run commands from project root in VS Code terminal unless a step says otherwise.

### 1. Start PostgreSQL and RustFS

```powershell
docker compose up -d
docker compose ps
```

Expected services:

```text
retail-lakehouse-ai-agent-postgres-1
retail-lakehouse-ai-agent-rustfs-1
```

PostgreSQL is available on localhost port 5433. RustFS API is available on port 9000 and RustFS console is available at http://localhost:9001.

### 2. Load CSV data into PostgreSQL

```powershell
uv run python src/retail_lakehouse/ingestion/load_source_data.py
```

### 3. Write Bronze 【entity-Delta¦canonical_name=Delta】 tables to RustFS

```powershell
uv run python src/retail_lakehouse/ingestion/postgres_to_bronze.py
```

Ingestion is manual in this project. Airflow DAG starts from dbt tasks, so complete Step 2 and Step 3 before triggering Airflow in manual mode.

In launcher mode, Step 2 is first-time data load only. Step 3 Bronze incremental load runs automatically during Start Project.

### 4. Start Airflow

```powershell
cd airflow
docker compose up -d
cd ..
```

Open Airflow UI:

```text
http://localhost:8080
```

Login with the Airflow username and password configured for your local setup. First startup can take a few minutes.

Note: airflow-airflow-init-1 showing Exited is normal. It is a one-time setup container. Scheduler, triggerer, dag-processor, worker, redis, postgres, and apiserver are the long-running Airflow services.

### 5. Trigger dbt pipeline in Airflow

In Airflow UI, open DAG named `orchestrate`, unpause it if needed, and trigger a new run.

DAG runs dbt source freshness, Silver Technical models, Silver Business model, Gold models and snapshots, and dbt tests in configured order.

Wait until all tasks show success. dbt normally runs inside Airflow for this project. Run dbt manually only for debugging.

### 6. Start Streamlit AI chat app

```powershell
uv run streamlit run app.py
```

Open Streamlit UI:

```text
http://localhost:8501
```

Sidebar should show active provider and model. Default values:

```text
Provider: gemini
Model: gemini-3.5-flash-lite
```

## Example Questions

Business SQL questions:

```text
What is the total revenue for Electronics category?
Which product category generated the highest revenue?
Which store generated the highest revenue?
```

ETL question:

```text
How is gold fact_orders built?
```

The agent uses keyword routing first. ETL style questions go to pipeline explanation flow. Business data questions go to SQL generation and DuckDB query flow.

## Screenshots

### Launcher menu

![Launcher menu](docs/screenshots/launcher-menu.png)

### Launcher Start completed

![Launcher Start completed](docs/screenshots/launcher-start-completed.png)

### Airflow DAG success

![Airflow DAG success](docs/screenshots/airflow-dag-success.png)

### Streamlit Electronics revenue answer

![Streamlit Electronics revenue answer](docs/screenshots/streamlit-electronics-revenue.png)

### DuckDB verification

![DuckDB verification](docs/screenshots/duckdb-verification.png)

### Launcher Stop completed

![Launcher Stop completed](docs/screenshots/launcher-stop-completed.png)

## Switch LLM Provider

Edit `.env`, then fully restart Streamlit. In manual mode, stop Streamlit with Ctrl+C and run Streamlit command again. In launcher mode, use Stop Project and then Start Project.

Use Gemini:

```text
LLM_PROVIDER=gemini
GEMINI_MODEL=gemini-3.5-flash-lite
```

Use Ollama local model:

```text
LLM_PROVIDER=ollama
OLLAMA_MODEL=llama3.1:8b
OLLAMA_BASE_URL=http://127.0.0.1:11434
```

Before using Ollama, install Ollama, start Ollama app or service, and pull model:

```powershell
ollama pull llama3.1:8b
```

Ollama runs fully local, but answers can be slow on CPU. Gemini is recommended for daily demo use.

## Stop Services

Preferred Windows method: use launcher Option 2, Stop Project.

Manual stop method is below.

Stop Streamlit with Ctrl+C in its terminal.

Stop Airflow:

```powershell
cd airflow
docker compose down
cd ..
```

Stop PostgreSQL and RustFS:

```powershell
docker compose down
```

Do not use `docker compose down -v` unless you want to delete local database and object storage volumes.

## Reuse This Architecture for Another Dataset

### Same retail or sales schema

This is the easiest reuse case.

1. Replace CSV files in data/raw with new files.
2. Keep same file names and same column names.
3. Keep same PostgreSQL database, RustFS bucket, dbt models, and agent prompts.
4. Run load_source_data.py again.
5. Run launcher Start Project, or run manual runbook again.
6. Ask validation questions in Streamlit and compare answers with known totals from source data.

### Different domain or different schema

Example domains: banking, healthcare, education, logistics, or HR.

1. Put new CSV files in data/raw.
2. Update load_source_data.py table creation and CSV loading logic for new tables and columns.
3. Update postgres_to_bronze.py table list for new source tables.
4. Update dbt source definitions for new Bronze tables.
5. Create or update Silver Technical models for cleaning, typing, and standard column names.
6. Create or update Silver Business model joins for the new domain.
7. Create or update Gold ephemeral models, dimension snapshots, and fact model.
8. Update snapshot unique keys and dbt tests for new primary keys.
9. Update AI agent schema context, table descriptions, column descriptions, and example questions.
10. Update ETL explanation keywords or text if Gold table names changed.
11. Use a new PostgreSQL database name and new RustFS bucket name in .env if old project data must be kept separate.
12. Update launcher container names, DAG name, ports, and DuckDB file path if project names or paths changed.
13. Run first-time data load, then launcher Start Project or full manual runbook.
14. Validate row counts, dbt tests, and at least three known-answer business questions before demo.

Architecture remains same. Main changes are source schema, dbt models, Gold design, and agent schema context.

## Troubleshooting

| Problem | Fix |
|---|---|
| Docker command fails | Start Docker Desktop and retry |
| Port 4213, 5433, 8080, 8501, 9000, or 9001 already in use | Stop old local process or old container using that port |
| airflow-airflow-init-1 shows Exited | Normal one-time Airflow setup container; check scheduler and apiserver health |
| FERNET_KEY warning in Airflow logs | Warning only for local setup; DAG can still run if Airflow services become healthy |
| Streamlit shows old provider or import error after code change | Fully stop Streamlit and start it again |
| Streamlit ASGI traceback with http.response.start error | Run uv sync; project requires Streamlit 1.62.0 or newer for Starlette compatibility |
| DuckDB lock error during Streamlit prompt | Close DuckDB UI and DuckDB terminal, then ask Streamlit prompt again |
| Gemini answer fails | Check internet, GOOGLE_API_KEY, GEMINI_API_KEY, and model name in .env |
| Ollama answer is very slow | Use Gemini for demo, or use a smaller Ollama model |
| Airflow page does not open immediately | Wait for Airflow containers to become healthy and refresh page |
| DAG fails at source freshness | Run ingestion Step 2 and Step 3 again, then trigger DAG |
| .env values not picked up | Restart the related service or Streamlit app after editing .env |

## Notes

- Root compose.yaml starts PostgreSQL and RustFS.
- airflow/docker-compose.yaml starts Airflow services.
- project_launcher.bat starts scripts/project_launcher.ps1.
- Launcher Stop preserves Docker volumes and data.
- Launcher uses a dedicated browser profile in Windows Temp folder for Streamlit and DuckDB pages, so personal browser tabs are not closed.
- commands_to_run.txt is personal local notes and is not required for project run.
- Keep API keys and passwords only in .env.