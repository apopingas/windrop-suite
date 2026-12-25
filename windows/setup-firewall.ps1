# Abre el puerto TCP 8765 solo en redes privadas (ejecutar como Administrador)
$ruleName = "WinDrop Server (TCP 8765 - Private)"
$existing = Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue
if ($existing) {
    Remove-NetFirewallRule -DisplayName $ruleName
}
New-NetFirewallRule `
    -DisplayName $ruleName `
    -Direction Inbound `
    -Protocol TCP `
    -LocalPort 8765 `
    -Profile Private `
    -Action Allow

Write-Host "Regla de Firewall creada: $ruleName (solo red Privada)." -ForegroundColor Green
