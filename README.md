# Enum

Enum is a small set of read-only scripts for collecting useful technical details from a computer, an authorized network host, or a website. It keeps the original command names while grouping the code by what each script checks.

## What's included

- Local machine inventory for Windows and Linux.
- SMB and SNMP inventory for network hosts you are allowed to check.
- Website checks for IPv4 and IPv6 DNS answers, HTTP and TLS details, public metadata files, and a bounded same-site page crawl. Reports include additional response headers and cookie security attributes without cookie values.
- JSON or CSV reports, with JSON comparison support in the Windows inventory scripts and website tools.
- An optional local report writer that can turn a JSON inventory into a clear Markdown summary and an HTML page with simple charts.

The website crawl reads pages and script assets only within its request limits. It records form metadata but never submits forms or reads submitted values.

## Folder layout

```text
scripts/
  local/       Linux machine inventory
  network/     Linux SMB and SNMP inventory
  web/         Website inventory (Bash launcher and Python implementation)
  windows/     Native PowerShell versions, grouped by local/network/web
  reports/     Shared PowerShell report functions and local report writer
```

The scripts in the repository root keep the original command names and launch their matching scripts under `scripts/`.

## Run on Linux

Use Bash. The website inventory needs Python 3.9 or newer. Install any optional tools noted by a script before using that feature.

```bash
bash enumerate_machine.sh
bash NetBIOS.sh --help
bash SNMP.sh --help
bash enumerate_website.sh --help
bash enumerate_website.sh https://example.com --mode full --report-path website.json
```

The website modes are `quick`, `full`, and `active`. Full mode follows same-site links up to the configured page and request limits. Active mode also checks a small fixed set of TCP ports on the target site.

## Coverage and scope

Enum keeps passive discovery separate from checks that contact the target. Its website report records the source and response evidence so another tool can review it without repeating the crawl. The design uses guidance from the [OWASP Web Security Testing Guide](https://owasp.org/www-project-web-security-testing-guide/) and ideas seen in [OWASP Amass](https://github.com/owasp-amass/amass) and [ProjectDiscovery httpx](https://github.com/projectdiscovery/httpx), such as asset mapping and structured host, address, TLS, and HTTP results. Enum does not copy or bundle their code. Any optional integrations must preserve the selected target scope and show what network activity they will perform.

## Run on Windows

Open PowerShell in the repository folder:

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\windows\local\enumerate_machine.ps1 -Mode full -ReportPath .\machine.json
powershell -ExecutionPolicy Bypass -File .\scripts\windows\network\NetBIOS.ps1 HOST
powershell -ExecutionPolicy Bypass -File .\scripts\windows\network\SNMP.ps1 HOST
powershell -ExecutionPolicy Bypass -File .\scripts\windows\web\enumerate_website.ps1 https://example.com -Mode full -ReportPath .\website.json
```

The root `.sh` commands also choose the PowerShell version when run from Git Bash. Windows SMB checks use the current Windows account. SNMP checks require `snmpwalk.exe` from Net-SNMP in `PATH`.

## Local report generation

The report writer reads a JSON inventory file and creates a Markdown tech summary plus a standalone HTML report. It works without a model; optional Ollama support can rewrite the narrative using a model already running on your computer. No inventory is sent to a hosted AI service.

```powershell
python .\scripts\reports\generate_report.py .\website.json --output .\report --ollama-model MODEL_NAME
```

Omit `--ollama-model` for the built-in summary. Charts are included when the inventory has countable data.

Use these scripts only on computers, network hosts, and websites you own or have permission to check. Reports can include system and network metadata, so store and share them with care.
