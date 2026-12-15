# Infraestructura de la sesión en AWS

Se necesitan Bash, jq, AWS CLI v2 con una sesión del dueño de la cuenta,
eksctl y kubectl. Verifique la cuenta con `aws sts get-caller-identity`.
Use nombres exclusivos del proyecto. Los scripts actualizan la configuración
de los repositorios, el rol y el presupuesto si ya existen con esos nombres.

| Variable | Por defecto | Uso |
|---|---|---|
| `AWS_REGION` | `us-east-1` | ECR y EKS |
| `EKS_CLUSTER` | `filtros` | Nombre del clúster y etiqueta de los discos |
| `ROLE_NAME` | `filtros-github-mejorado` | Rol exclusivo del flujo |
| `GITHUB_REPOSITORY` | `Slylem0/infra-filtros-mejorado` | Repositorio autorizado |
| `BUDGET_NAME` | `filtros-mensual` | Presupuesto de toda la cuenta |
| `BUDGET_EMAIL`, `BUDGET_USD` | sin definir | Correo y límite mensual en dólares |

1. `./bootstrap.sh` prepara ECR privado. Conserva las diez imágenes más
   recientes por repositorio, incluidas las del generador en `despachador`.
   Sin correo omite Budgets. Con correo exige el importe y configura avisos
   de gasto real al superar el 80 % y el 100 %. Si cambia el correo, revise
   las suscripciones en Budgets. Las alertas pueden tardar y no cortan el gasto.
2. `./oidc.sh` prepara el proveedor de GitHub, el rol y la
   configuración. Se puede ejecutar antes de encender el clúster. Repítalo
   después de cada creación para registrar la entrada de acceso de EKS.
3. `./cluster.sh up` usa [ClusterConfig](cluster.yaml). Elegimos eksctl
   porque agrupa la red, IAM y los nodos en pilas de CloudFormation que se
   eliminan juntas. Los nodos usan subredes públicas sin NAT Gateway, sin
   SSH y sin balanceador para el servicio. EBS CSI usa un rol propio por
   cuenta de servicio. El proveedor OIDC de EKS es distinto del de GitHub.
4. `./cluster.sh status` consulta el estado y los discos del lote.
   `./cluster.sh down` pide el nombre como confirmación (`--yes` la omite).
   **Borra los datos y todos los balanceadores de la VPC dedicada**. No
   comparta esta VPC. Revisa las pilas, la red al eliminarla, los nodos, sus discos raíz y
   los EBS etiquetados. Ante un error revise CloudFormation y EC2, corrija
   la causa y repita el apagado. No dé por terminada la sesión con recursos
   pendientes. ECR sigue ocupando espacio después del apagado.

## Tarifas de referencia

Valores en USD para planear la sesión. Confirme la tarifa de Virginia del
Norte y la versión de Kubernetes antes de crear el clúster.

| Concepto | Referencia oficial |
|---|---|
| [Plano de control de EKS](https://aws.amazon.com/eks/pricing/) | 0,10 por clúster y hora en soporte estándar |
| [EC2 Linux bajo demanda en us-east-1](https://aws.amazon.com/ec2/instance-types/t3/) | 0,1504 por t3a.xlarge y hora, seis nodos |
| [EBS gp3](https://aws.amazon.com/ebs/pricing/) | 0,08 por GB-mes en el ejemplo de AWS, prorrateado. Incluya los discos raíz y el PVC |

Cada trabajador pide 2 CPU. Un nodo con 2 vCPU deja menos de 2 asignables.
Con tres nodos de 4 vCPU cabe un trabajador en cada uno y queda espacio
para el Job y el sistema. Se eligió capacidad bajo demanda para evitar
interrupciones durante la comparación. Vigile también los créditos de CPU
de las T3a, las [IPv4 públicas](https://aws.amazon.com/vpc/pricing/), la
transferencia y el [almacenamiento en ECR](https://aws.amazon.com/ecr/pricing/).
La factura real se consulta en Billing.
