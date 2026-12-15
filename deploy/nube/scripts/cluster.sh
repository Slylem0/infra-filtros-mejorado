#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
# shellcheck source-path=SCRIPTDIR
source ./comun.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export KUBECONFIG="$tmp/config"
args=(--name "$EKS_CLUSTER" --region "$AWS_REGION")
pila="eksctl-$EKS_CLUSTER-cluster"
estado=$(cluster)
if [[ $estado != null ]]; then
    jq -e '.tags.proyecto=="filtros-curso"' <<<"$estado" >/dev/null || {
        echo "El clúster no lleva la etiqueta proyecto=filtros-curso." >&2
        exit 1
    }
fi

# Conservar los ID de los discos raíz antes de que desaparezcan los nodos.
# Solo incluir discos con DeleteOnTermination, nunca adjuntos manuales.
raices=""
registrar_raices() {
    local instancias
    instancias=$(aws ec2 describe-instances --filters "Name=vpc-id,Values=$vpc" \
        "Name=tag:eks:cluster-name,Values=$EKS_CLUSTER" --output json)
    raices=$(jq -r '[.Reservations[].Instances[] | .RootDeviceName as $nombre |
        .BlockDeviceMappings[] | select(.DeviceName==$nombre and .Ebs.DeleteOnTermination) |
        .Ebs.VolumeId] | unique | join(",")' <<<"$instancias")
}

discos() {
    local datos sistema='[]'
    datos=$(aws ec2 describe-volumes --filters "Name=tag:filtros-sesion,Values=$EKS_CLUSTER" \
        --query 'Volumes[].{id:VolumeId,estado:State}' --output json)
    if [[ -n $raices ]]; then
        sistema=$(aws ec2 describe-volumes --filters "Name=volume-id,Values=$raices" \
            --query 'Volumes[].{id:VolumeId,estado:State}' --output json)
    fi
    jq -cn --argjson a "$datos" --argjson b "$sistema" '$a + $b | unique_by(.id)'
}

balanceadores() {
    local modernos clasicos
    modernos=$(aws elbv2 describe-load-balancers --query "LoadBalancers[?VpcId=='$vpc'].LoadBalancerArn" --output text)
    clasicos=$(aws elb describe-load-balancers --query "LoadBalancerDescriptions[?VPCId=='$vpc'].LoadBalancerName" --output text)
    for arn in $modernos; do
        aws elbv2 delete-load-balancer --load-balancer-arn "$arn"
    done
    for nombre in $clasicos; do
        aws elb delete-load-balancer --load-balancer-name "$nombre"
    done
}

case ${1:-} in
up)
    if [[ $estado == null ]]; then
        sed -e "s/^  name: filtros$/  name: $EKS_CLUSTER/" -e "s/^  region: us-east-1$/  region: $AWS_REGION/" \
            cluster.yaml > "$tmp/cluster.yaml"
        eksctl create cluster -f "$tmp/cluster.yaml" --write-kubeconfig=false
    fi
    aws eks wait cluster-active "${args[@]}"
    aws eks update-kubeconfig "${args[@]}"
    aws eks wait addon-active --cluster-name "$EKS_CLUSTER" --addon-name aws-ebs-csi-driver
    kubectl -n kube-system rollout status deployment/ebs-csi-controller --timeout=300s
    for addon in eks-pod-identity-agent metrics-server vpc-cni; do
        aws eks wait addon-active --cluster-name "$EKS_CLUSTER" --addon-name "$addon"
    done
    kubectl -n kube-system rollout status daemonset/eks-pod-identity-agent --timeout=300s
    kubectl -n kube-system rollout status deployment/metrics-server --timeout=300s
    kubectl apply -f - <<YAML
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: gp3
  annotations:
    storageclass.kubernetes.io/is-default-class: "true"
provisioner: ebs.csi.aws.com
parameters:
  type: gp3
  encrypted: "true"
  tagSpecification_1: "filtros-sesion=$EKS_CLUSTER"
volumeBindingMode: WaitForFirstConsumer
reclaimPolicy: Delete
YAML
    kubectl get nodes

    ;;
status)
    jq 'if . then {name,status,version} else "Clúster ausente" end' <<<"$estado"
    discos
    ;;
down)
    if [[ ${2:-} != --yes ]]; then
        read -rp "¿Borrar $EKS_CLUSTER, su VPC dedicada y los datos? Escriba el nombre: " respuesta
        [[ $respuesta == "$EKS_CLUSTER" ]] || exit 1
    fi
    if [[ $estado != null ]]; then
        vpc=$(jq -er '.resourcesVpcConfig.vpcId' <<<"$estado")
        # No tocar una VPC externa aunque el clúster tenga el mismo nombre.
        propia=$(aws cloudformation list-stack-resources --stack-name "$pila" \
            --query "StackResourceSummaries[?ResourceType=='AWS::EC2::VPC'].PhysicalResourceId" --output text)
        [[ $propia == "$vpc" ]] || { echo "VPC ajena a $pila" >&2; exit 1; }
        registrar_raices
        # Eliminar la infraestructura sin competir con selfHeal de Argo.
        balanceadores
        eksctl delete cluster "${args[@]}" --wait --disable-nodegroup-eviction
        aws eks wait cluster-deleted "${args[@]}"
        modernos=$(aws elbv2 describe-load-balancers --query "LoadBalancers[?VpcId=='$vpc'].LoadBalancerArn" --output json)
        clasicos=$(aws elb describe-load-balancers --query "LoadBalancerDescriptions[?VPCId=='$vpc'].LoadBalancerName" --output json)
        nat=$(aws ec2 describe-nat-gateways --filter "Name=vpc-id,Values=$vpc" \
            --query "NatGateways[?State!='deleted' && State!='failed'].NatGatewayId" --output json)
        echo "ELB $modernos $clasicos · NAT $nat"
        [[ $modernos == '[]' && $clasicos == '[]' && $nat == '[]' ]] || exit 1
        redes=$(aws ec2 describe-vpcs --filters "Name=vpc-id,Values=$vpc" --query 'length(Vpcs)' --output json)
        [[ $redes == 0 ]] || { echo "Queda la VPC $vpc. Revise nodos y balanceadores." >&2; exit 1; }
    fi
    for intento in {1..30}; do
        pendientes=$(discos)
        [[ $pendientes == '[]' ]] && break
        libres=$(jq -r '.[]|select(.estado=="available").id' <<<"$pendientes")
        for id in $libres; do
            echo "Borrando EBS huérfano $id"
            aws ec2 delete-volume --volume-id "$id"
        done
        echo "Esperando los discos ($intento/30)"
        sleep 5
    done
    pendientes=$(discos)
    pilas=$(aws cloudformation describe-stacks --query "Stacks[?starts_with(StackName,'eksctl-$EKS_CLUSTER-')].StackName" --output json)
    nodos=$(aws ec2 describe-instances --filters "Name=tag:eks:cluster-name,Values=$EKS_CLUSTER" \
        "Name=instance-state-name,Values=pending,running,stopping,stopped,shutting-down" \
        --query 'Reservations[].Instances[].InstanceId' --output json)
    estado=$(cluster)
    echo "Clúster: $estado · Pilas: $pilas · Nodos: $nodos · Discos: $pendientes"
    [[ $estado == null && $pilas == '[]' && $nodos == '[]' && $pendientes == '[]' ]] || exit 1
    echo "Apagado verificado. ECR, IAM y el presupuesto se conservan."
    ;;
*) echo "Uso: $0 up|status|down [--yes]" >&2; exit 2 ;;
esac
