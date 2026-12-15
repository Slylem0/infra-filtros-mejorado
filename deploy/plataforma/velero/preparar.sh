#!/usr/bin/env bash
set -euo pipefail
export AWS_REGION=us-east-1
: "${EKS_CLUSTER:?}" "${VELERO_BUCKET:?}"
[[ $EKS_CLUSTER =~ ^[a-zA-Z0-9][a-zA-Z0-9_-]{0,56}$ && $VELERO_BUCKET =~ ^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$ ]] || exit 2
cuenta=$(aws sts get-caller-identity --query Account --output text)
rol=velero-$EKS_CLUSTER
bucket=(--bucket "$VELERO_BUCKET" --expected-bucket-owner "$cuenta")
# Crear solamente ante un 404. Recrear un bucket propio en us-east-1 altera sus ACL.
if ! error=$(aws s3api head-bucket "${bucket[@]}" 2>&1); then
  [[ $error == *'(404)'* ]] || { echo "$error" >&2; exit 1; }
  aws s3api create-bucket --bucket "$VELERO_BUCKET"
fi
aws s3api put-public-access-block "${bucket[@]}" --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
aws s3api put-bucket-encryption "${bucket[@]}" --server-side-encryption-configuration \
  '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'
aws s3api put-bucket-versioning "${bucket[@]}" --versioning-configuration Status=Enabled

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/confianza" <<JSON
{"Version":"2012-10-17","Statement":[{
  "Effect":"Allow","Principal":{"Service":"pods.eks.amazonaws.com"},
  "Action":["sts:AssumeRole","sts:TagSession"],
  "Condition":{"StringEquals":{
    "aws:RequestTag/eks-cluster-arn":"arn:aws:eks:us-east-1:$cuenta:cluster/$EKS_CLUSTER",
    "aws:RequestTag/kubernetes-namespace":"velero",
    "aws:RequestTag/kubernetes-service-account":"velero"
  }}
}]}
JSON
if aws iam get-role --role-name "$rol" >/dev/null; then
  aws iam update-assume-role-policy --role-name "$rol" --policy-document "file://$tmp/confianza"
else
  aws iam create-role --role-name "$rol" --assume-role-policy-document "file://$tmp/confianza"
fi
vol="arn:aws:ec2:us-east-1:$cuenta:volume/*"
snap="arn:aws:ec2:us-east-1::snapshot/*"
cat > "$tmp/permisos" <<JSON
{"Version":"2012-10-17","Statement":[
  {"Effect":"Allow","Action":"s3:ListBucket","Resource":"arn:aws:s3:::$VELERO_BUCKET"},
  {"Effect":"Allow","Action":["s3:GetObject","s3:PutObject","s3:DeleteObject",
    "s3:AbortMultipartUpload","s3:ListMultipartUploadParts"],"Resource":"arn:aws:s3:::$VELERO_BUCKET/*"},
  {"Effect":"Allow","Action":["ec2:DescribeVolumes","ec2:DescribeSnapshots"],"Resource":"*",
    "Condition":{"StringEquals":{"aws:RequestedRegion":"us-east-1"}}},
  {"Effect":"Allow","Action":["ec2:CreateSnapshot","ec2:CreateVolume"],"Resource":["$vol","$snap"]},
  {"Effect":"Allow","Action":"ec2:CreateTags","Resource":["$vol","$snap"],
    "Condition":{"StringEquals":{"ec2:CreateAction":["CreateSnapshot","CreateVolume"]}}},
  {"Effect":"Allow","Action":"ec2:DeleteSnapshot","Resource":"$snap",
    "Condition":{"StringLike":{"ec2:ResourceTag/velero.io/backup":"*"}}}
]}
JSON
aws iam put-role-policy --role-name "$rol" --policy-name respaldos --policy-document "file://$tmp/permisos"
asoc=(--cluster-name "$EKS_CLUSTER" --namespace velero --service-account velero)
arn="arn:aws:iam::$cuenta:role/$rol"
id=$(aws eks list-pod-identity-associations "${asoc[@]}" --query 'associations[0].associationId' --output text)
if [[ $id == None ]]; then
  aws eks create-pod-identity-association "${asoc[@]}" --role-arn "$arn"
else
  aws eks update-pod-identity-association --cluster-name "$EKS_CLUSTER" --association-id "$id" --role-arn "$arn"
fi
