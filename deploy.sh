
set -e
cd "$(dirname "$0")"

NIVEAU=$1
if [ "$NIVEAU" != "1" ] && [ "$NIVEAU" != "2" ]; then
  echo "Usage : ./deploy.sh 1   ou   ./deploy.sh 2"
  exit 1
fi


RESOURCE_GROUP="rg-projet-k8s"
CLUSTER_NAME="aks-projet-k8s"
LOCATION="francecentral"
NODE_COUNT=2
NODE_SIZE="Standard_D2s_v3"
NAMESPACE="projet"


echo "=== 1. Groupe de ressources Azure ==="
az group create --name $RESOURCE_GROUP --location $LOCATION --output none


echo "=== 2. Cluster Kubernetes managé (AKS) ==="
if az aks show --resource-group $RESOURCE_GROUP --name $CLUSTER_NAME --output none 2>/dev/null; then
  echo "Le cluster existe déjà, on le réutilise."
else
  echo "Création du cluster (environ 10 minutes)..."
  az aks create \
    --resource-group $RESOURCE_GROUP \
    --name $CLUSTER_NAME \
    --node-count $NODE_COUNT \
    --node-vm-size $NODE_SIZE \
    --tier free \
    --generate-ssh-keys \
    --output none
fi


az aks get-credentials --resource-group $RESOURCE_GROUP --name $CLUSTER_NAME --overwrite-existing
kubectl get nodes


echo "=== 3. Namespace et mots de passe ==="
kubectl create namespace $NAMESPACE --dry-run=client -o yaml | kubectl apply -f -


if kubectl get secret wordpress-secret -n $NAMESPACE > /dev/null 2>&1; then
  echo "Les secrets existent déjà."
else
  kubectl create secret generic wordpress-secret -n $NAMESPACE \
    --from-literal=WORDPRESS_DB_PASSWORD=$(openssl rand -hex 16) \
    --from-literal=WORDPRESS_AUTH_KEY=$(openssl rand -hex 32) \
    --from-literal=WORDPRESS_SECURE_AUTH_KEY=$(openssl rand -hex 32) \
    --from-literal=WORDPRESS_LOGGED_IN_KEY=$(openssl rand -hex 32) \
    --from-literal=WORDPRESS_NONCE_KEY=$(openssl rand -hex 32) \
    --from-literal=WORDPRESS_AUTH_SALT=$(openssl rand -hex 32) \
    --from-literal=WORDPRESS_SECURE_AUTH_SALT=$(openssl rand -hex 32) \
    --from-literal=WORDPRESS_LOGGED_IN_SALT=$(openssl rand -hex 32) \
    --from-literal=WORDPRESS_NONCE_SALT=$(openssl rand -hex 32)
  kubectl create secret generic wordpress-admin -n $NAMESPACE \
    --from-literal=password=$(openssl rand -hex 12)
fi


echo "=== 4. Déploiement de la base de données et de l'application (niveau $NIVEAU) ==="
kubectl apply -f k8s/mariadb.yaml
kubectl apply -f k8s/niveau$NIVEAU/wordpress.yaml

echo "Attente du démarrage des conteneurs..."
kubectl rollout status deployment/mariadb -n $NAMESPACE --timeout=5m
kubectl rollout status deployment/wordpress -n $NAMESPACE --timeout=5m


echo "=== 5. Adresse de l'application ==="
if [ "$NIVEAU" = "2" ]; then
  # Azure met environ 1 minute à créer le load balancer et son IP publique
  echo "Attente de l'IP publique du load balancer..."
  IP=""
  while [ -z "$IP" ]; do
    sleep 5
    IP=$(kubectl get service wordpress -n $NAMESPACE -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
  done
  URL="http://$IP"
else
  # Pas de load balancer au niveau 1 : on ouvre un tunnel temporaire
  # pour que le script puisse installer WordPress
  kubectl port-forward service/wordpress 8080:80 -n $NAMESPACE > /dev/null 2>&1 &
  TUNNEL_PID=$!
  sleep 5
  URL="http://localhost:8080"
fi
echo "Adresse : $URL"


echo "=== 6. Installation de WordPress ==="
until curl -s -o /dev/null "$URL/wp-admin/install.php"; do
  echo "WordPress ne répond pas encore..."
  sleep 5
done

# On remplit le formulaire d'installation de WordPress avec curl
# (si WordPress est déjà installé, cette requête ne change rien)
ADMIN_PASSWORD=$(kubectl get secret wordpress-admin -n $NAMESPACE -o jsonpath='{.data.password}' | base64 --decode)
curl -s -o /dev/null "$URL/wp-admin/install.php?step=2" \
  --data-urlencode "weblog_title=Projet Kubernetes EFREI" \
  --data-urlencode "user_name=admin" \
  --data-urlencode "admin_password=$ADMIN_PASSWORD" \
  --data-urlencode "admin_password2=$ADMIN_PASSWORD" \
  --data-urlencode "admin_email=admin@example.com" \
  --data-urlencode "blog_public=0"

# Vérification : le titre du site est stocké dans la base de données
if curl -s "$URL/" | grep -q "Projet Kubernetes EFREI"; then
  echo "OK : le site répond et lit bien la base de données."
else
  echo "ATTENTION : le site ne répond pas comme prévu."
fi

if [ "$NIVEAU" = "1" ]; then
  kill $TUNNEL_PID        # on ferme le tunnel temporaire
fi


echo ""
echo "=== Résultat ==="
kubectl get pods,services -n $NAMESPACE -o wide
echo ""
if [ "$NIVEAU" = "1" ]; then
  echo "Pour accéder au site, lancer :"
  echo "   kubectl -n $NAMESPACE port-forward service/wordpress 8080:80"
  echo "puis ouvrir $URL"
else
  echo "Site accessible sur : $URL"
fi
echo "Administration : $URL/wp-admin  (utilisateur : admin / mot de passe : $ADMIN_PASSWORD)"
echo "Pour tout supprimer : ./destroy.sh"
