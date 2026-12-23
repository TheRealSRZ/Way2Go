param($name)
Add-Type -AssemblyName System.Drawing, System.Windows.Forms
$b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
"screen $b"
$w = 460; $h = 340
$i = New-Object System.Drawing.Bitmap $w, $h
$g = [System.Drawing.Graphics]::FromImage($i)
$g.CopyFromScreen($b.Right - $w, $b.Bottom - $h, 0, 0, $i.Size)
$m = New-Object System.IO.MemoryStream
$i.Save($m, [System.Drawing.Imaging.ImageFormat]::Jpeg)
"SHOT $name " + [Convert]::ToBase64String($m.ToArray())
