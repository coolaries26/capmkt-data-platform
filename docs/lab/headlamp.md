Run these steps inside your Ubuntu 22.04.5 WSL terminal to deploy Headlamp via kubectl (without needing Helm) and access it from your Windows web browser.

1. Deploy Headlamp & Create Admin Permissions

Run these commands in your WSL terminal to install Headlamp and create an admin service account:
bash
# 1. Deploy Headlamp into your cluster
```bash
kubectl apply -f https://raw.githubusercontent.com/kubernetes-sigs/headlamp/main/kubernetes-headlamp.yaml

# 2. Create a ServiceAccount and grant cluster-admin access
kubectl create serviceaccount headlamp-admin -n kube-system
kubectl create clusterrolebinding headlamp-admin --serviceaccount=kube-system:headlamp-admin --clusterrole=cluster-admin
```

2. Wait for the Pod & Forward the Port

Wait until the Headlamp pod shows Running:
```bash
kubectl get pods -n kube-system -w
```
(Press Ctrl + C once headlamp-... is 1/1 Running.)
Forward the port so your Windows browser can reach it inside WSL:
```bash
kubectl port-forward -n kube-system service/headlamp 8085:80 
```
(Leave this terminal tab open while using the dashboard.)

3. Generate Your Login Token & Open in Windows

Open a second WSL terminal tab and generate your login token:
```bash
kubectl create token headlamp-admin -n kube-system
```
1. Copy the entire token string printed in your terminal.
2. Open your Windows browser (Chrome, Edge, etc.) and go to http://localhost:8085.
3. Paste the token into the ID Token box and click Authenticate.

### Troubleshooting WSL Port Access

If http://localhost:8085 does not load in Windows due to WSL2 networking:
• Grab your WSL IP address in WSL:bash
```bash
hostname -I | awk '{print $1}'
```
• Open http://<WSL-IP>:8085 in your Windows browser instead.

### Expose the Headlamp service as a NodePort for persistent access without running kubectl port-forward, and use standard kubectl scaling or deletion commands when you want to stop or remove it.

1. Enable Persistent Access (NodePort)

Instead of a temporary port-forward tunnel, change the Headlamp service type to NodePort so Kubernetes keeps a static port open on your WSL node automatically.
1. Patch the Headlamp service to use NodePort (assigning static port 30080):bash
```bash
kubectl patch svc headlamp -n kube-system -p '{"spec": {"type": "NodePort", "ports": [{"port": 80, "targetPort": 4466, "nodePort": 30080}]}}'
```
2. Find your WSL or Node IP address:
	• Try your WSL IP first:bash
```bash
hostname -I | awk '{print $1}'
```
	• (Note: If you use Kind or Minikube inside WSL, use kubectl get nodes -o wide and copy the INTERNAL-IP instead.)
3. Access the GUI persistently in your Windows browser at:
http://<IP-ADDRESS>:30080
(Whenever you need to log back in, generate a fresh token with kubectl create token headlamp-admin -n kube-system.)

### How to Stop or Remove Headlamp

Choose between pausing the dashboard temporarily (keeping your setup intact) or deleting it completely:

|Goal	|Command(s) to Run in WSL|
|---|---|
| **Pause  temporarily** (stops the pod, keeps config & NodePort)|	kubectl scale deployment headlamp -n kube-system --replicas=0|
|**Resume later** (starts the pod back up)|	kubectl scale deployment headlamp -n kube-system --replicas=1|
|**Delete completely** (removes pod, service, and admin account)|	kubectl delete -f https://githubusercontent.com, kubectl delete clusterrolebinding headlamp-admin, kubectl delete serviceaccount headlamp-admin -n kube-system|
