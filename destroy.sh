#!/bin/bash
# =============================================================
# Supprime toutes les ressources Azure du projet
# (cluster AKS, machines, disques, load balancer, IP publique)
# =============================================================

RESOURCE_GROUP="rg-projet-k8s"

echo "Suppression du groupe de ressources $RESOURCE_GROUP..."
az group delete --name $RESOURCE_GROUP --yes --no-wait
echo "Suppression lancée : elle se termine en arrière-plan en quelques minutes."
