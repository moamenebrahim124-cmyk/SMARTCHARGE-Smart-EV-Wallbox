# Deploys the prebuilt Mission Control backend bundle (D:\app\.deploy\fn) to the
# live Neon Function "smartcharge". No --env: the existing REGISTRATION_KEY is
# inherited, and AGENT_ACTIONS_MODE stays at its built-in default "simulate".
# Requires a network that can reach console.neon.tech (Neon login + API).
$ErrorActionPreference = 'Stop'
$src = Join-Path $PSScriptRoot '..\..\.deploy\fn'
npx --yes neonctl@8.11.3 me | Out-Null
if ($LASTEXITCODE -ne 0) { npx --yes neonctl@8.11.3 auth }
npx --yes neonctl@8.11.3 functions deploy smartcharge --project-id lingering-block-27400561 --branch br-ancient-butterfly-b94k3ia3 --src $src --no-bundle
npx --yes neonctl@8.11.3 functions get smartcharge --project-id lingering-block-27400561 --branch br-ancient-butterfly-b94k3ia3
