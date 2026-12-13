# Enum

Small scripts for local machine, network, and website inventory.

## Layout

- `scripts/local/` collects information from the machine running the script.
- `scripts/network/` checks SMB and SNMP on a specified host.
- `scripts/web/` checks a website's DNS, HTTP/TLS details, and public metadata files.

The scripts in the repository root keep the old command names and call the matching script under `scripts/`.

## Run

Use Bash to run a script. Install the tools it needs first.

```bash
bash enumerate_machine.sh
bash NetBIOS.sh --help
bash SNMP.sh --help
bash enumerate_website.sh --help
```

Use these scripts only on systems and sites you own or have permission to check.
