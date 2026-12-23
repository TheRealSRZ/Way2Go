Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type 'using System;using System.Runtime.InteropServices;public class K{[DllImport("user32.dll")]public static extern void keybd_event(byte k,byte s,uint f,UIntPtr e);}'
function WinN { [K]::keybd_event(0x5B,0,0,[UIntPtr]::Zero);[K]::keybd_event(0x4E,0,0,[UIntPtr]::Zero);[K]::keybd_event(0x4E,0,2,[UIntPtr]::Zero);[K]::keybd_event(0x5B,0,2,[UIntPtr]::Zero) }
WinN; Start-Sleep 4
$root=[Windows.Automation.AutomationElement]::RootElement
foreach($top in $root.FindAll('Children',[Windows.Automation.Condition]::TrueCondition)){
  "window: $($top.Current.Name) / $($top.Current.ClassName)"
  if($top.Current.Name -match 'otification'){
    foreach($e in $top.FindAll('Descendants',[Windows.Automation.Condition]::TrueCondition)){
      "  $($e.Current.ControlType.ProgrammaticName) $($e.Current.Name)"
      if($e.Current.Name -match 'disturb' -and $e.Current.ControlType.ProgrammaticName -match 'Button'){
        $p=$null
        if($e.TryGetCurrentPattern([Windows.Automation.TogglePattern]::Pattern,[ref]$p)){$p.Toggle();"  toggled: $($p.Current.ToggleState)"}
        elseif($e.TryGetCurrentPattern([Windows.Automation.InvokePattern]::Pattern,[ref]$p)){$p.Invoke();"  invoked"}
      }
    }
  }
}
Start-Sleep 1
WinN; Start-Sleep 2
