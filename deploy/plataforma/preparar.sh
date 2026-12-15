#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
# shellcheck source-path=SCRIPTDIR
source ../nube/scripts/comun.sh
case ${1:-} in
  velero) destino=$VELERO_BUCKET; espacio=velero; servicio=velero ;;
  loki) destino=$LOKI_BUCKET; espacio=monitoring; servicio=$LOKI_SA ;;
  *) exit 2 ;;
esac
rol=$1-$EKS_CLUSTER
bucket=(--bucket "$destino" --expected-bucket-owner "$cuenta")
# Crear solamente ante un 404. Recrear un bucket propio en us-east-1 altera sus ACL.
if ! error=$(aws s3api head-bucket "${bucket[@]}" 2>&1); then
  [[ $error == *'(404)'* ]] || { echo "$error" >&2; exit 1; }
  aws s3api create-bucket --bucket "$destino"
  aws s3api put-bucket-tagging "${bucket[@]}" --tagging "TagSet=[{Key=filtros-sesion,Value=$EKS_CLUSTER}]"
else
  aws s3api get-bucket-tagging "${bucket[@]}" --output json |
    jq -e --arg c "$EKS_CLUSTER" 'any(.TagSet[]; .Key=="filtros-sesion" and .Value==$c)' >/dev/null
fi
aws s3api put-public-access-block "${bucket[@]}" --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
aws s3api put-bucket-encryption "${bucket[@]}" --server-side-encryption-configuration \
  '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'
if [[ $1 == velero ]]; then
  aws s3api put-bucket-versioning "${bucket[@]}" --versioning-configuration Status=Enabled
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/confianza" <<JSON
{"Version":"2012-10-17","Statement":[{
  "Effect":"Allow","Principal":{"Service":"pods.eks.amazonaws.com"},
  "Action":["sts:AssumeRole","sts:TagSession"],
  "Condition":{"StringEquals":{
    "aws:RequestTag/eks-cluster-arn":"arn:aws:eks:us-east-1:$cuenta:cluster/$EKS_CLUSTER",
    "aws:RequestTag/kubernetes-namespace":"$espacio",
    "aws:RequestTag/kubernetes-service-account":"$servicio"
  }}
}]}
JSON
if aws iam get-role --role-name "$rol" >/dev/null; then
  aws iam update-assume-role-policy --role-name "$rol" --policy-document "file://$tmp/confianza"
else
  aws iam create-role --role-name "$rol" --assume-role-policy-document "file://$tmp/confianza"
  aws iam wait role-exists --role-name "$rol"
fi
vol="arn:aws:ec2:us-east-1:$cuenta:volume/*"
snap="arn:aws:ec2:us-east-1::snapshot/*"
cat > "$tmp/permisos" <<JSON
{"Version":"2012-10-17","Statement":[
  {"Effect":"Allow","Action":"s3:ListBucket","Resource":"arn:aws:s3:::$destino"},
  {"Effect":"Allow","Action":["s3:GetObject","s3:PutObject","s3:DeleteObject",
    "s3:AbortMultipartUpload","s3:ListMultipartUploadParts"],"Resource":"arn:aws:s3:::$destino/*"},
  {"Effect":"Allow","Action":["ec2:DescribeVolumes","ec2:DescribeSnapshots"],"Resource":"*",
    "Condition":{"StringEquals":{"aws:RequestedRegion":"us-east-1"}}},
  {"Effect":"Allow","Action":["ec2:CreateSnapshot","ec2:CreateVolume"],"Resource":["$vol","$snap"]},
  {"Effect":"Allow","Action":"ec2:CreateTags","Resource":["$vol","$snap"],
    "Condition":{"StringEquals":{"ec2:CreateAction":["CreateSnapshot","CreateVolume"]}}},
  {"Effect":"Allow","Action":"ec2:DeleteSnapshot","Resource":"$snap",
    "Condition":{"StringLike":{"ec2:ResourceTag/velero.io/backup":"*"}}}
]}
JSON
if [[ $1 == loki ]]; then
  jq '.Statement |= map(select(.Resource | tostring | contains("arn:aws:s3:")))' "$tmp/permisos" > "$tmp/s3"
  mv "$tmp/s3" "$tmp/permisos"
fi
aws iam put-role-policy --role-name "$rol" --policy-name "$1" --policy-document "file://$tmp/permisos"
asoc=(--cluster-name "$EKS_CLUSTER" --namespace "$espacio" --service-account "$servicio")
arn="arn:aws:iam::$cuenta:role/$rol"
id=$(aws eks list-pod-identity-associations "${asoc[@]}" --query 'associations[0].associationId' --output text)
if [[ $id == None ]]; then
  for intento in {1..12}; do
    if aws eks create-pod-identity-association "${asoc[@]}" --role-arn "$arn"; then break; fi
    (( intento < 12 )) || exit 1
    sleep 5
  done
else
  aws eks update-pod-identity-association --cluster-name "$EKS_CLUSTER" --association-id "$id" --role-arn "$arn"
fi
