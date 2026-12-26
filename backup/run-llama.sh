sudo mkdir -p /usr/local/var/log
sudo chown root:wheel $PLIST_PATH
sudo cp $PLIST_NAME 
sudo chmod 644 /Library/LaunchDaemons/local.llama.MODELNAME.plist
sudo launchctl bootstrap system $PLIST_PATH
curl -H "Authorization: Bearer API_KEY" http://localhost:8001/health