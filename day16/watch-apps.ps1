<#
watch-apps.ps1: homework Exercise 2/3. Every 2 seconds, call /greetings on both apps and print one
line with the time and both HTTP status codes. Prints a marker whenever a status changes, so the
"first 200 again" moment is easy to find. Stop with Ctrl+C.

  .\heyjobs-labs\day16\watch-apps.ps1 | Tee-Object -FilePath $HOME\day16-timeline.txt
#>
param([int]$IntervalSeconds = 2)

$apps = [ordered]@{
    'secrets(file)' = 'http://hello-py-secrets.localhost:8080/greetings'
    'env'           = 'http://hello-py-env.localhost:8080/greetings'
}
$last = @{}
while ($true) {
    $parts = foreach ($name in $apps.Keys) {
        # curl.exe resolves *.localhost by itself (PowerShell's own cmdlets don't).
        $code = curl.exe -s -o NUL -m 5 -w '%{http_code}' $apps[$name]
        $mark = if ($last.ContainsKey($name) -and $last[$name] -ne $code) { ' <- changed' } else { '' }
        $last[$name] = $code
        '{0}={1}{2}' -f $name, $code, $mark
    }
    '{0:HH:mm:ss}  {1}' -f (Get-Date), ($parts -join '   ')
    Start-Sleep -Seconds $IntervalSeconds
}
