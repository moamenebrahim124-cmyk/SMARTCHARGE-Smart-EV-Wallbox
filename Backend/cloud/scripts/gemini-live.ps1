# Runs the REAL Gemini check (npm run test:gemini-live) with a key typed at a
# hidden prompt. The key lives only in this process's environment and is
# removed afterwards; it is never written to disk or printed.
$secure = Read-Host 'Gemini API key (input hidden)' -AsSecureString
$bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
try {
  $env:GEMINI_API_KEY = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
  Push-Location (Join-Path $PSScriptRoot '..')
  npm run test:gemini-live
} finally {
  Pop-Location
  [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
  Remove-Item Env:GEMINI_API_KEY -ErrorAction SilentlyContinue
}
