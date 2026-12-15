#https://llama-cpp.com/getting-started/#how-to-install-llama-cpp-on-your-mac

source .env

${SERVER_PATH} \
  -m ${MODEL_PATH} \
  --port ${LLAMA_PORT} \
  --api-key ${API_KEY}s