FROM nodered/node-red:5.0.12@sha256:00fffe22270e5d7428240f1ba249dcb5ef7559e2744ffe0878d6d5eb94d032c8

# @flowfuse/node-red-dashboard: Dashboard 2.0
RUN npm install --no-audit --no-update-notifier --no-fund \
    @flowfuse/node-red-dashboard@1.37.0
