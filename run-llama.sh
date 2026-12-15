sudo mkdir -p /usr/local/var/log
sudo chown root:wheel /Library/LaunchDaemons/local.llama.MODELNAME.plist
sudo chmod 644 /Library/LaunchDaemons/local.llama.MODELNAME.plist
sudo launchctl bootstrap system /Library/LaunchDaemons/local.llama.MODELNAME.plist
curl -H "Authorization: Bearer API_KEY" http://localhost:8001/health