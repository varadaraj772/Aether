import subprocess
import sys
from xml.sax.saxutils import escape


def notify(title, message):
    if sys.platform == "darwin":
        safe_title = title.replace('"', '\\"')
        safe_message = message.replace('"', '\\"')
        try:
            subprocess.run(
                [
                    "osascript",
                    "-e",
                    f'display notification "{safe_message}" with title "{safe_title}"',
                ],
                check=False,
                capture_output=True,
            )
        except Exception:
            pass
        return

    if sys.platform == "win32":
        safe_title = escape(str(title)).replace("'", "''")
        safe_message = escape(str(message)).replace("'", "''")
        ps_script = (
            "[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] > $null;"
            "$xml = [Windows.UI.Notifications.ToastNotificationManager]::GetTemplateContent("
            "[Windows.UI.Notifications.ToastTemplateType]::ToastText02);"
            "$nodes = $xml.GetElementsByTagName('text');"
            f"$nodes[0].AppendChild($xml.CreateTextNode('{safe_title}')) > $null;"
            f"$nodes[1].AppendChild($xml.CreateTextNode('{safe_message}')) > $null;"
            "$toast = [Windows.UI.Notifications.ToastNotification]::new($xml);"
            "[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('Aether').Show($toast);"
        )
        try:
            creation_flags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
            subprocess.run(
                ["powershell", "-NoProfile", "-NonInteractive", "-Command", ps_script],
                check=False,
                capture_output=True,
                creationflags=creation_flags,
            )
        except Exception:
            pass
