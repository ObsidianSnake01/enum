# Enum

Small scripts for local machine, network, and website inventory.

## Layout

- `scripts/local/` collects information from the machine running the script.
- `scripts/network/` checks SMB and SNMP on a specified host.
- `scripts/web/` checks a website's DNS, HTTP/TLS details, and public metadata files.
- `scripts/windows/` contains native PowerShell versions of all four scripts.

The scripts in the repository root keep the old command names and call the matching script under `scripts/`.

## Run on Linux

Use Bash to run a script. Install the tools it needs first.

```bash
bash enumerate_machine.sh
bash NetBIOS.sh --help
bash SNMP.sh --help
bash enumerate_website.sh --help
```

## Run on Windows

Open PowerShell in the repository folder:

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\windows\enumerate_machine.ps1
powershell -ExecutionPolicy Bypass -File .\scripts\windows\NetBIOS.ps1 HOST
powershell -ExecutionPolicy Bypass -File .\scripts\windows\SNMP.ps1 HOST
powershell -ExecutionPolicy Bypass -File .\scripts\windows\enumerate_website.ps1 https://example.com
```

The root `.sh` commands also select the PowerShell version when run from Git Bash. Windows uses the current account for SMB. The SNMP script needs `snmpwalk.exe` from Net-SNMP in `PATH`.

Use these scripts only on systems and sites you own or have permission to check.
