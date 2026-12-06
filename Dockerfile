FROM nodered/node-red:5.0.10

# @flowfuse/node-red-dashboard: Dashboard 2.0
RUN npm install --no-audit --no-update-notifier --no-fund \
    @flowfuse/node-red-dashboard@1.37.0
