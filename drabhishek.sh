#!/bin/bash

echo "=================================================="
echo "Welcome to Dr. Abhishek Cloud Tutorial!"
echo "Subscribe to the channel: https://www.youtube.com/@drabhishek.5460/videos"
echo "=================================================="
echo ""

echo "=== Configuration Setup ==="
read -p "Enter your region (e.g., us-central1): " REGION
read -p "Enter zone for subnet-a (e.g., ${REGION}-a): " ZONE_A
read -p "Enter zone for subnet-b (e.g., ${REGION}-b): " ZONE_B
read -p "Enter zone for utility VM (e.g., ${REGION}-a): " UTILITY_ZONE

echo ""
echo "Using configuration:"
echo "Region:       $REGION"
echo "Zone A:       $ZONE_A"
echo "Zone B:       $ZONE_B"
echo "Utility Zone: $UTILITY_ZONE"
echo ""

PROJECT_ID=$(gcloud config get-value project)
echo "Project ID: $PROJECT_ID"

# ── TASK 1: Firewall Rules ────────────────────────────────────
echo ""
echo "=== TASK 1: Configuring Firewall Rules ==="

gcloud compute firewall-rules create app-allow-http \
    --network=my-internal-app \
    --action=allow \
    --direction=ingress \
    --target-tags=lb-backend \
    --source-ranges=10.10.0.0/16 \
    --rules=tcp:80

gcloud compute firewall-rules create app-allow-health-check \
    --network=my-internal-app \
    --action=allow \
    --direction=ingress \
    --target-tags=lb-backend \
    --source-ranges=130.211.0.0/22,35.191.0.0/16 \
    --rules=tcp

echo "Firewall rules created successfully!"

# ── TASK 2: Instance Templates & Groups ──────────────────────
echo ""
echo "=== TASK 2: Creating Instance Templates and Groups ==="

gcloud compute instance-templates create instance-template-1 \
    --machine-type=e2-micro \
    --network=my-internal-app \
    --subnet=subnet-a \
    --no-address \
    --tags=lb-backend \
    --metadata=startup-script-url=gs://spls/gsp216/startup.sh \
    --region=$REGION

gcloud compute instance-templates create instance-template-2 \
    --machine-type=e2-micro \
    --network=my-internal-app \
    --subnet=subnet-b \
    --no-address \
    --tags=lb-backend \
    --metadata=startup-script-url=gs://spls/gsp216/startup.sh \
    --region=$REGION

echo "Waiting for instance templates..."
sleep 30

gcloud compute instance-groups managed create instance-group-1 \
    --template=instance-template-1 \
    --base-instance-name=instance-group-1 \
    --size=1 \
    --zone=$ZONE_A

gcloud compute instance-groups managed create instance-group-2 \
    --template=instance-template-2 \
    --base-instance-name=instance-group-2 \
    --size=1 \
    --zone=$ZONE_B

echo "Waiting for instance groups..."
sleep 60

gcloud compute instance-groups managed set-autoscaling instance-group-1 \
    --zone=$ZONE_A \
    --min-num-replicas=1 \
    --max-num-replicas=1 \
    --target-cpu-utilization=0.8

gcloud compute instance-groups managed set-autoscaling instance-group-2 \
    --zone=$ZONE_B \
    --min-num-replicas=1 \
    --max-num-replicas=1 \
    --target-cpu-utilization=0.8

echo "Creating utility VM..."
gcloud compute instances create utility-vm \
    --machine-type=e2-micro \
    --network=my-internal-app \
    --subnet=subnet-a \
    --private-network-ip=10.10.20.50 \
    --zone=$UTILITY_ZONE \
    --tags=lb-backend

echo "Waiting for all instances to be fully ready..."
sleep 90

# ── Verify Backends ───────────────────────────────────────────
echo ""
echo "=== Verifying Backends ==="

# FIX: --filter en lugar de --zone para gcloud instances list
INSTANCE_1_IP=$(gcloud compute instances list \
    --filter="name~'instance-group-1.*' AND zone:($ZONE_A)" \
    --format="value(networkInterfaces[0].networkIP)")

INSTANCE_2_IP=$(gcloud compute instances list \
    --filter="name~'instance-group-2.*' AND zone:($ZONE_B)" \
    --format="value(networkInterfaces[0].networkIP)")

[ -z "$INSTANCE_1_IP" ] && INSTANCE_1_IP="10.10.20.2"
[ -z "$INSTANCE_2_IP" ] && INSTANCE_2_IP="10.10.30.2"

echo "Instance 1 IP: $INSTANCE_1_IP"
echo "Instance 2 IP: $INSTANCE_2_IP"
echo ""

# FIX: variables de shell correctamente escapadas en el bloque SSH
gcloud compute ssh utility-vm --zone=$UTILITY_ZONE \
    --tunnel-through-iap \
    --command='
MAX=3
echo "--- Testing instance-group-1 ---"
for i in $(seq 1 $MAX); do
    if curl -sf --connect-timeout 10 '"$INSTANCE_1_IP"' > /dev/null; then
        echo "OK: connected to instance-group-1"
        curl -s '"$INSTANCE_1_IP"'
        break
    fi
    echo "Attempt $i/$MAX failed, retrying in 10s..."
    sleep 10
done

echo ""
echo "--- Testing instance-group-2 ---"
for i in $(seq 1 $MAX); do
    if curl -sf --connect-timeout 10 '"$INSTANCE_2_IP"' > /dev/null; then
        echo "OK: connected to instance-group-2"
        curl -s '"$INSTANCE_2_IP"'
        break
    fi
    echo "Attempt $i/$MAX failed, retrying in 10s..."
    sleep 10
done
' || echo "SSH check failed — continuando con la configuracion del ILB..."

# ── TASK 3: Internal Load Balancer ───────────────────────────
echo ""
echo "=== TASK 3: Configuring Internal Load Balancer ==="

gcloud compute health-checks create tcp my-ilb-health-check \
    --port=80 \
    --region=$REGION

gcloud compute backend-services create my-ilb-backend-service \
    --load-balancing-scheme=INTERNAL \
    --protocol=TCP \
    --health-checks=my-ilb-health-check \
    --health-checks-region=$REGION \
    --region=$REGION

gcloud compute backend-services add-backend my-ilb-backend-service \
    --instance-group=instance-group-1 \
    --instance-group-zone=$ZONE_A \
    --region=$REGION

gcloud compute backend-services add-backend my-ilb-backend-service \
    --instance-group=instance-group-2 \
    --instance-group-zone=$ZONE_B \
    --region=$REGION

gcloud compute addresses create my-ilb-ip \
    --region=$REGION \
    --subnet=subnet-b \
    --addresses=10.10.30.5

gcloud compute forwarding-rules create my-ilb \
    --load-balancing-scheme=INTERNAL \
    --network=my-internal-app \
    --subnet=subnet-b \
    --address=10.10.30.5 \
    --ip-protocol=TCP \
    --ports=80 \
    --backend-service=my-ilb-backend-service \
    --backend-service-region=$REGION \
    --region=$REGION

echo "Waiting for load balancer to be fully operational..."
sleep 60

# ── Final Verification ────────────────────────────────────────
echo ""
echo "=== Final Verification ==="

gcloud compute ssh utility-vm --zone=$UTILITY_ZONE \
    --tunnel-through-iap \
    --command='
MAX=5
echo "--- Testing ILB at 10.10.30.5 ---"
for i in $(seq 1 $MAX); do
    if curl -sf --connect-timeout 10 10.10.30.5 > /dev/null; then
        echo "OK: ILB is working!"
        echo ""
        echo "Load balancing in action (3 requests):"
        for r in 1 2 3; do
            echo "Request $r:"
            curl -s 10.10.30.5
            echo ""
            sleep 2
        done
        exit 0
    fi
    echo "Attempt $i/$MAX failed, retrying in 15s..."
    sleep 15
done
echo "ILB test failed — puede que las instancias aun esten inicializando."
' || echo "SSH final test fallido — prueba manualmente con los comandos de abajo."

echo ""
echo "=================================================="
echo "Setup completado!"
echo ""
echo "Resumen de infraestructura:"
echo "  Firewall rules : app-allow-http, app-allow-health-check"
echo "  Templates      : instance-template-1, instance-template-2"
echo "  Groups         : instance-group-1 ($ZONE_A), instance-group-2 ($ZONE_B)"
echo "  ILB            : my-ilb (10.10.30.5)"
echo "  Utility VM     : utility-vm ($UTILITY_ZONE)"
echo ""
echo "Comandos para prueba manual:"
echo "  gcloud compute ssh utility-vm --zone=$UTILITY_ZONE --tunnel-through-iap"
echo "  curl 10.10.20.2   # backend 1"
echo "  curl 10.10.30.2   # backend 2"
echo "  curl 10.10.30.5   # ILB"
echo ""
echo "Thank you for following Dr. Abhishek Cloud Tutorial!"
echo "Don't forget to subscribe: https://www.youtube.com/@drabhishek.5460/videos"
echo "=================================================="
