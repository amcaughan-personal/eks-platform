# Monitoring

The `monitoring` add-on (kube-prometheus-stack, `gitops/addons/monitoring`) runs Prometheus,
Alertmanager and Grafana in the `monitoring` namespace, with the cluster's own metrics,
dashboards and alerts (nodes, pods, Kubernetes itself). It keeps nothing: Prometheus holds two
days in memory-backed storage, and the cluster is disposable.

## Opening it

```bash
kubectl -n monitoring port-forward svc/monitoring-grafana 3000:80          # http://localhost:3000
kubectl -n monitoring get secret monitoring-grafana -o jsonpath='{.data.admin-password}' | base64 -d
kubectl -n monitoring port-forward svc/monitoring-prometheus 9090          # alerts and queries
kubectl -n monitoring port-forward svc/monitoring-alertmanager 9093        # firing alerts
```

Grafana's user is `admin`. Alerts aren't sent anywhere: they show in Alertmanager and in
Grafana's alerting pages.

## What a tenant brings

Everything goes in the tenant's own namespace, from its repo, like the rest of its workloads:

- **Metrics:** a `ServiceMonitor` (or `PodMonitor`) pointing at its pods' metrics endpoint.
  Prometheus reads them from every namespace, and the tenant's network policy lets Prometheus
  (and only Prometheus) in from the `monitoring` namespace.
- **Alerts:** `PrometheusRule`s.
- **Dashboards:** ConfigMaps labelled `grafana_dashboard: "1"`, each holding a dashboard's
  JSON. Grafana loads them from every namespace.

The platform knows nothing about what a tenant measures.

## On kind

The same add-on runs on the local cluster. Under WSL2 the kernel's clock drifts, so processes'
start times (`process_start_time_seconds`) creep forward and `AlertmanagerClusterCrashlooping`
fires although nothing restarted: ignore it there.
