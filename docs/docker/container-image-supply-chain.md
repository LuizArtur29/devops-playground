# Container Image Supply Chain

> **Status:** implementação local e Container Build CI validadas. A primeira execução bem-sucedida ocorreu no GitHub Actions em 18 de dezembro de 2026.


## Visão geral

Este documento descreve a arquitetura atualmente utilizada para construir e empacotar a imagem do backend do projeto `devops-playground`.

O objetivo da refatoração foi separar claramente as responsabilidades de build e runtime, reduzir a superfície de ataque da imagem final, aumentar a reprodutibilidade do processo e introduzir conceitos de supply chain security no fluxo de entrega da aplicação.

A arquitetura atual utiliza:

- Wolfi como base do ambiente de build;
- Maven Wrapper para controlar a versão do Maven;
- checksum SHA-256 para validar a distribuição do Maven;
- Melange para empacotar a aplicação como APK;
- assinatura do APK;
- geração de SBOM SPDX durante o empacotamento;
- apko para composição da imagem OCI final;
- lockfile do apko para registrar e controlar o grafo resolvido de pacotes (com modo de regeneração para CI de validação);
- runtime non-root;
- runtime sem shell;
- runtime sem gerenciador de pacotes.

---

## Arquitetura do fluxo

O fluxo completo é:

```text
Código-fonte
    |
    v
Dockerfile
Wolfi Builder
    |
    v
OpenJDK 21 JDK
    |
    v
Maven Wrapper
versão + SHA-256
    |
    v
Spring Boot JAR
    |
    v
Melange
    |
    v
APK assinado
    |
    +----> SBOM SPDX
    |
    v
apko
apko.yaml + apko.lock.json
    |
    v
Imagem OCI
Wolfi + OpenJDK 21 JRE + helpdesk-api
    |
    v
Runtime non-root
sem shell
sem apk
```

O Dockerfile não é mais responsável pela imagem final de runtime.

Ele existe somente como ambiente de build da aplicação.

A imagem final é produzida pelo apko a partir do pacote APK gerado pelo Melange.

---

# 1. Dockerfile de build

Arquivo:

```text
backend/Dockerfile
```

Conteúdo atual:

```dockerfile
FROM cgr.dev/chainguard/wolfi-base@sha256:d59fd2d1d21e913b12a8d56064e9aaf61f818289bd18b17132a0c4fde2358cea AS builder

WORKDIR /workspace

RUN apk add --no-cache \
    openjdk-21-default-jdk=21.0.12.1-r2

COPY mvnw .
COPY .mvn .mvn
COPY pom.xml .

RUN ./mvnw -B dependency:go-offline

COPY src src

RUN ./mvnw -B package -DskipTests
```

## Responsabilidade

Esse estágio é responsável apenas por:

1. criar um ambiente de build baseado em Wolfi;
2. instalar o JDK 21;
3. baixar as dependências Maven;
4. compilar a aplicação;
5. gerar o JAR do Spring Boot.

O runtime não é criado pelo Dockerfile.

---

## Base Wolfi fixada por digest

A imagem utilizada no builder é:

```text
cgr.dev/chainguard/wolfi-base@sha256:d59fd2d1d21e913b12a8d56064e9aaf61f818289bd18b17132a0c4fde2358cea
```

O uso de digest evita que o conteúdo da imagem mude silenciosamente mantendo apenas a mesma tag.

Isso melhora:

- previsibilidade;
- auditabilidade;
- reprodutibilidade;
- controle sobre atualizações da base.

---

## JDK fixado por versão

O builder instala:

```text
openjdk-21-default-jdk=21.0.12.1-r2
```

O pacote é instalado explicitamente com uma versão determinada.

Isso evita que uma atualização do repositório Wolfi altere automaticamente o JDK utilizado no build.

---

# 2. Maven Wrapper

A aplicação utiliza Maven Wrapper.

Arquivos relevantes:

```text
backend/mvnw
backend/.mvn/
backend/.mvn/wrapper/maven-wrapper.properties
```

A distribuição atualmente utilizada é:

```text
Apache Maven 3.9.16
```

O Maven não é instalado como pacote dentro do builder.

O próprio wrapper controla qual versão deve ser utilizada.

---

## Verificação SHA-256

O arquivo `maven-wrapper.properties` possui checksum da distribuição Maven.

Valor atualmente validado:

```text
5af3b743dd8b876b5c45da33b676251e5f1687712644abb4ee519ca56e1d89ce
```

Essa verificação reduz o risco de o wrapper executar uma distribuição Maven diferente da esperada.

O fluxo é:

```text
mvnw
  |
  v
download Maven 3.9.16
  |
  v
verificação SHA-256
  |
  v
execução do Maven
```

---

# 3. `.dockerignore`

O contexto enviado ao Docker é controlado por uma estratégia de allow-list.

A ideia é começar ignorando tudo e permitir apenas os arquivos necessários ao build.

Exemplo:

```dockerignore
**

!Dockerfile
!pom.xml
!mvnw
!.mvn/
!.mvn/**
!src/
!src/**
```

Isso reduz:

- tamanho do contexto;
- envio acidental de arquivos sensíveis;
- arquivos desnecessários disponíveis durante o build;
- possibilidade de alteração do cache por arquivos irrelevantes.

---

# 4. Artefato Java

O Maven gera o JAR em:

```text
/workspace/target/backend-0.0.1-SNAPSHOT.jar
```

O script de build extrai esse arquivo do container builder e o coloca em:

```text
backend/target/backend-0.0.1-SNAPSHOT.jar
```

Esse JAR passa a ser a entrada para o Melange.

---

# 5. Melange

Arquivo de configuração:

```text
backend/melange.yaml
```

O Melange é utilizado para transformar o JAR da aplicação em um pacote APK.

Fluxo:

```text
Spring Boot JAR
      |
      v
melange.yaml
      |
      v
helpdesk-api APK
```

O pacote gerado atualmente possui nome semelhante a:

```text
helpdesk-api-0.0.1-r0.apk
```

e é armazenado em:

```text
backend/packages/x86_64/
```

---

## Estrutura do pacote

O APK gerado inclui a aplicação em:

```text
/app/app.jar
```

Durante a inspeção do pacote foi confirmada uma estrutura equivalente a:

```text
.SIGN.RSA256.melange.rsa.pub
.PKGINFO
.melange.yaml
app/
app/app.jar
var/lib/db/sbom/helpdesk-api-0.0.1-r0.spdx.json
```

---

# 6. Assinatura do APK

O Melange assina o APK gerado.

Chaves utilizadas:

```text
backend/melange.rsa
backend/melange.rsa.pub
```

A chave privada:

```text
backend/melange.rsa
```

não deve ser versionada.

Ela deve permanecer protegida e ignorada pelo Git.

A chave pública:

```text
backend/melange.rsa.pub
```

é utilizada pelo apko para confiar no repositório local onde o pacote da aplicação é disponibilizado.

---

## Segurança da chave privada

A chave privada possui permissões restritas.

Exemplo esperado:

```text
600
```

Ela deve ser legível somente pelo usuário proprietário.

---

# 7. SBOM

Durante o empacotamento com Melange é gerado um SBOM no formato SPDX.

Arquivo observado dentro do APK:

```text
var/lib/db/sbom/helpdesk-api-0.0.1-r0.spdx.json
```

SBOM significa:

```text
Software Bill of Materials
```

Ele representa um inventário de componentes relacionados ao artefato.

O SBOM pode posteriormente ser utilizado em etapas como:

- análise de vulnerabilidades;
- auditoria;
- inventário de dependências;
- geração de attestations;
- políticas de supply chain;
- investigação de CVEs.

---

# 8. apko

Arquivo principal:

```text
backend/apko.yaml
```

O apko é responsável por criar a imagem OCI final.

Diferentemente de um Dockerfile tradicional de runtime, o apko monta a imagem diretamente a partir dos pacotes declarados.

A imagem atual contém essencialmente:

```text
OpenJDK 21 JRE
+
certificados
+
helpdesk-api
```

A aplicação é instalada através do APK produzido pelo Melange.

---

## Repositório local

O apko utiliza um repositório local criado durante o build do pacote.

O pacote:

```text
helpdesk-api
```

é instalado a partir desse repositório.

A chave pública do Melange é adicionada ao keyring para permitir a validação do pacote assinado.

---

# 9. Runtime Java

A configuração do `backend/apko.yaml` utiliza `openjdk-21-jre`. O binário de entrada é:

```text
/usr/lib/jvm/java-21-openjdk/bin/java
```

Na primeira validação, o runtime informou Java `21.0.12.1-r2`. Em uma execução posterior de `APKO_LOCK_MODE=regenerate`, o teste local informou:

```text
openjdk version "21.0.12.1" 2026-08-18
OpenJDK Runtime Environment openjdk-21-21.0.12.1-r4
OpenJDK 64-Bit Server VM openjdk-21-21.0.12.1-r4 (mixed mode, sharing)
```

Essa diferença de revisão é um exemplo prático de por que **regenerar o lockfile não é o mesmo que validar um conjunto imutável de dependências**. O JDK do estágio builder, por sua vez, permanece configurado explicitamente como `openjdk-21-default-jdk=21.0.12.1-r2`.

---

# 10. Entrypoint e comando

A imagem final foi validada com:

```text
Entrypoint=["/usr/lib/jvm/java-21-openjdk/bin/java"]
Cmd=["-jar","/app/app.jar"]
```

O processo principal do container é, portanto:

```text
/usr/lib/jvm/java-21-openjdk/bin/java -jar /app/app.jar
```

Não existe shell intermediário no processo de inicialização.

---

# 11. Usuário non-root

A imagem é executada com:

```text
UID 65532
```

Valor validado:

```text
User=65532
```

Isso evita executar a aplicação como `root`.

O objetivo é reduzir o impacto de uma eventual exploração da aplicação ou do runtime.

---

# 12. Runtime sem shell

Foi testada a existência de:

```text
/bin/sh
```

O Docker retornou:

```text
stat /bin/sh: no such file or directory
```

Portanto o runtime final não possui `/bin/sh`.

A ausência de shell reduz ferramentas disponíveis dentro da imagem e diminui a superfície de ataque.

---

# 13. Runtime sem package manager

Também foi testada a existência de:

```text
/sbin/apk
```

O Docker retornou:

```text
stat /sbin/apk: no such file or directory
```

Portanto o runtime final não contém o gerenciador de pacotes APK.

Isso evita alterações do ambiente através de instalação de novos pacotes durante a execução.

---

# 14. apko lockfile

Arquivo versionável: `backend/apko.lock.json`.

O `apko lock` resolve e registra o conjunto de pacotes da imagem, incluindo dependências. A construção usa `apko build ... --lockfile apko.lock.json`. Esse controle é específico da resolução de pacotes do apko: ele **não fixa automaticamente** dependências Maven, o código-fonte, o conteúdo do JAR nem todas as demais entradas do build.

## Modos no `scripts/build-image.sh`

O script suporta `APKO_LOCK_MODE` com dois valores:

| Modo | Comportamento | Uso |
|---|---|---|
| `existing` (padrão) | Usa o `backend/apko.lock.json` presente, sem regenerá-lo | Build local controlado |
| `regenerate` | Executa `apko lock apko.yaml` **depois** de gerar o APK local | Validação do fluxo com pacote novo |

```bash
# Utiliza o lockfile existente
./scripts/build-image.sh

# Regenera o lockfile para o APK da execução atual
APKO_LOCK_MODE=regenerate ./scripts/build-image.sh
```

**Atenção:** o APK local pode mudar de conteúdo e assinatura entre execuções. Regenerar o lockfile pode atualizar também pacotes Wolfi; na prática observamos uma mudança do runtime Java de `r2` para `r4`. Portanto, o modo `regenerate` **não demonstra reprodução byte a byte** e não deve atualizar automaticamente o lockfile versionado em um commit.

Para uma CI de release, a atualização de dependências deve ocorrer em um processo deliberado de revisão; será preciso também tratar a identidade de assinatura e a estabilidade do APK local.

## Validação local em 18 de dezembro de 2026

O apko v1.4.6 falhou durante a composição do SBOM SPDX do pacote Wolfi `PQC-MLDSA-1-r0`. O script passou a utilizar o apko v1.5.21, fixado por digest.

Com a nova versão, os modos `existing` e `regenerate` completaram o build e passaram em `scripts/validate-image.sh`. O lockfile gerado permaneceu idêntico ao anterior, com 51 pacotes, incluindo o runtime `openjdk-21-jre=21.0.13.1-r2`. Os SBOMs SPDX 2.3 foram gerados nos dois builds.

Esse resultado demonstra a estabilidade das entradas testadas localmente, incluindo o JAR reutilizado do cache e a mesma chave de assinatura do Melange. A validação com chave efêmera no GitHub Actions está registrada na seção 24.

---

# 15. Imagem final

Nome utilizado localmente:

```text
helpdesk-api:wolfi-amd64
```

Tamanho observado via `docker image inspect`:

```text
434473071 bytes
```

aproximadamente:

```text
414 MiB
```

Esse valor corresponde ao tamanho descompactado reportado pelo Docker.

O arquivo OCI gerado pelo apko pode possuir tamanho em disco significativamente menor por utilizar camadas comprimidas.

---

# 16. Script de build

Arquivo: `scripts/build-image.sh`.

O script orquestra somente a **construção e o carregamento local** da imagem; os testes foram extraídos para `scripts/validate-image.sh`.

```text
verificar pré-requisitos e arquivos
             |
             v
Docker builder (Wolfi + Maven Wrapper)
             |
             v
extrair backend-0.0.1-SNAPSHOT.jar
             |
             v
limpar artefatos de builds anteriores
             |
             v
Melange -> APK assinado + SBOM
             |
             v
ajustar ownership dos pacotes
             |
             v
apko lock (apenas no modo regenerate)
             |
             v
apko build --lockfile -> OCI tar
             |
             v
ajustar ownership do tar
             |
             v
docker load
```

## Execução

Na raiz do repositório:

```bash
./scripts/build-image.sh
./scripts/validate-image.sh helpdesk-api:wolfi-amd64
```

Para testar a regeneração do lockfile:

```bash
APKO_LOCK_MODE=regenerate ./scripts/build-image.sh
./scripts/validate-image.sh helpdesk-api:wolfi-amd64
```

O `build-image.sh` termina com `Build Completed Successfully` quando conclui o processo de build e load. O `validate-image.sh` emite `Runtime validation passed` quando os testes passam. São **resultados distintos**.

A versão `backend-0.0.1-SNAPSHOT.jar` ainda está fixa no script e no `melange.yaml`; a parametrização do nome/versão está pendente.

---

# 17. Validações automáticas — `validate-image.sh`

Arquivo: `scripts/validate-image.sh`.

Esse script é executável localmente e poderá ser chamado por GitHub Actions, para evitar duplicação da lógica de teste.

```bash
./scripts/validate-image.sh helpdesk-api:wolfi-amd64
```

Ele valida:

1. A existência da imagem no Docker local.
2. `.Config.User` igual a `65532` (não-root).
3. Entrypoint exatamente `[/usr/lib/jvm/java-21-openjdk/bin/java]`.
4. `Cmd` exatamente `["-jar", "/app/app.jar"]`.
5. `java -version` indicando OpenJDK 21.
6. Existência de `/app/app.jar` e do binário Java no filesystem exportado.
7. Ausência dos caminhos específicos `/bin/sh` e `/sbin/apk` no filesystem exportado.

O script utiliza `docker create` + `docker export` para verificar caminhos do filesystem sem considerar qualquer falha de `docker run` como prova de ausência. Os containers e arquivos temporários de inspeção são limpos ao final.

**Escopo do teste:** a validação verifica os caminhos `/bin/sh` e `/sbin/apk` e as demais propriedades esperadas do runtime. A CI também executa o smoke test HTTP do Actuator e a análise de vulnerabilidades com Trivy.

---

# 18. Ownership dos artefatos

Melange e apko executam em containers e podem criar arquivos pertencentes ao usuário `root` no bind mount do host.

Para evitar a necessidade de executar manualmente:

```text
sudo chown
```

o script de build obtém:

```text
HOST_UID
HOST_GID
```

e corrige o ownership dos artefatos após a geração.

Isso permite que os artefatos continuem pertencendo ao usuário que executou o build no host.

---

# 19. Limpeza dos artefatos anteriores

Como builds antigos podem possuir arquivos pertencentes ao `root`, a limpeza não depende diretamente de `rm` executado pelo usuário do host.

Ela é realizada por um container Wolfi sobre o bind mount.

Isso permite remover com segurança os artefatos gerados anteriormente pelo pipeline.

Arquivos temporários e gerados incluem:

```text
backend/target/
backend/packages/
backend/helpdesk-api.tar
```

---

# 20. Arquivos que devem ser versionados

A configuração da supply chain deve ficar no repositório:

```text
backend/Dockerfile
backend/.dockerignore
backend/mvnw
backend/.mvn/
backend/pom.xml
backend/src/
backend/melange.yaml
backend/apko.yaml
backend/apko.lock.json
backend/melange.rsa.pub            # chave pública LOCAL, não segredo
scripts/build-image.sh
scripts/validate-image.sh
.github/workflows/container-build.yml
docs/docker/container-image-supply-chain.md
```

O workflow `.github/workflows/container-build.yml` foi validado no GitHub Actions e reutiliza os scripts locais.

Atenção: uma chave pública gerada efemeramente pela CI precisa corresponder à chave privada que assinou aquele APK. A chave pública local versionada é apropriada para o fluxo local, mas não deve ser tomada como chave de confiança persistente de todos os builds futuros.

---

# 21. Arquivos que não devem ser versionados

Artefatos de build e informações sensíveis não devem ser enviados ao Git.

Exemplos:

```text
backend/melange.rsa
backend/target/
backend/packages/
backend/helpdesk-api.tar
```

A chave privada do Melange é especialmente sensível e deve permanecer fora do repositório.

---

# 22. Controles de supply chain implementados

| Camada | Controle atual |
|---|---|
| Base do builder | Wolfi fixado por digest |
| JDK do builder | versão explícita |
| Maven | Maven Wrapper |
| Distribuição Maven | SHA-256 |
| Contexto Docker | allow-list no `.dockerignore` |
| Aplicação | empacotada como APK |
| APK | assinado pelo Melange |
| SBOM | SPDX gerado no pacote |
| Runtime | composto com apko |
| Grafo de pacotes apko | `apko.lock.json` |
| Runtime user | UID 65532 |
| Shell | ausente |
| Package manager | ausente |
| Entry point | Java direto |
| Build local | `scripts/build-image.sh` |
| Validação local | `scripts/validate-image.sh` |
| CI dedicada | build, smoke test, Trivy e upload de artefatos validados |

---

# 23. Motivo da separação entre Dockerfile e runtime

Anteriormente seria possível utilizar um Dockerfile multi-stage contendo:

```text
builder
+
runner
```

A arquitetura atual separa esses papéis.

Agora:

```text
Dockerfile
=
build da aplicação
```

e:

```text
Melange + apko
=
empacotamento e runtime
```

Essa separação permite estudar e controlar de forma independente:

- compilação;
- empacotamento;
- assinatura;
- dependências do runtime;
- composição da imagem;
- SBOM;
- políticas de segurança;
- reprodutibilidade.

---

# 24. Estado atualmente validado

**Comprovado em execuções locais:**

- builder Wolfi com OpenJDK 21 e Maven Wrapper;
- checksum configurado da distribuição Maven;
- geração do JAR Spring Boot;
- geração do APK assinado via Melange;
- SBOM SPDX presente no pacote APK;
- imagem composta com apko e lockfile;
- `docker load` da imagem OCI;
- runtime OpenJDK 21 funcional;
- aplicação iniciando e posteriormente rodando no Compose com serviços de apoio;
- UID `65532`, entrypoint e comando corretos;
- ausência dos caminhos `/bin/sh` e `/sbin/apk` nos testes;
- `scripts/build-image.sh` no modo `regenerate` concluído;
- `scripts/validate-image.sh` concluído com `Runtime validation passed`.

## Validação no GitHub Actions em 18 de dezembro de 2026

- [PR #34](https://github.com/LuizArtur29/devops-playground/pull/34) para `dev`.
- [Container Build CI — execução 50360986267](https://github.com/LuizArtur29/devops-playground/actions/runs/50360986267) concluída com sucesso em 2 min 28 s.
- [PR Validation — execução 50360985935](https://github.com/LuizArtur29/devops-playground/actions/runs/50360985935) com testes Maven e validação de infraestrutura aprovados.
- A CI gerou uma chave RSA efêmera, construiu a imagem, validou o runtime e obteve `UP` em `/actuator/health`.
- Os artefatos foram baixados e conferidos. O lockfile local e o da CI registraram os mesmos 51 pacotes e versões. O registro do APK `helpdesk-api` e a chave pública do Melange diferiram entre as execuções.
- Os dois SBOMs SPDX 2.3 foram gerados e o relatório SARIF do Trivy registrou zero achados nas severidades `HIGH` e `CRITICAL` no momento da análise.

Naquela execução, a assinatura por identidade com Cosign e a reprodutibilidade byte a byte de todo o pipeline ainda estavam pendentes.

---

# 25. Limitações e trabalhos pendentes

## Dependências Maven

O checksum do Maven Wrapper valida o ZIP do Maven, não todas as dependências da aplicação. Precisamos avaliar políticas de atualização e verificação de dependências Maven separadamente.

## Chaves de assinatura

Localmente o Melange usa `backend/melange.rsa` (privada, **nunca versionar**) e `backend/melange.rsa.pub` (pública). A CI de validação gera e remove chaves efêmeras a cada execução. O Cosign utiliza a identidade OIDC do workflow para assinar os artefatos OCI de desenvolvimento. A política de identidade dos pacotes APK de release ainda precisa ser definida.

## `--privileged` no Melange

O script local utiliza `docker run --privileged` para permitir Bubblewrap. Isso amplia os privilégios do container no host. Antes de usar o mesmo fluxo em um runner de CI com segredos ou permissões de publicação, avaliar alternativa de execução mais restrita. Inicialmente, CI de validação sem credenciais de deploy.

## Lockfile e APK local

O modo `regenerate` resolve pacotes novamente e pode variar revisões do Wolfi; o APK assinado também pode variar. A CI de validação não deve apresentar esse modo como prova de total imutabilidade ou como aprovação de atualizações de dependências sem revisão.

## Nome e versão do JAR

`backend-0.0.1-SNAPSHOT.jar` e a versão `0.0.1` aparecem explicitamente em etapas diferentes. É desejável derivar a versão do POM ou de uma variável de build.

## Ciclo de execução

A CI executa o smoke test HTTP do serviço com PostgreSQL, Redis e RabbitMQ em Docker Compose. Faltam testes de integração das operações de negócio e dos serviços de apoio.

## Artefatos

Os SBOMs locais e o tar OCI gerados devem ficar fora do Git. A CI disponibiliza os SBOMs, o lockfile da execução e o relatório SARIF como artefatos com retenção de 14 dias. A imagem de produção deverá ser identificada e publicada por digest.

## Publicação da imagem de desenvolvimento no GHCR

Em pushes para `dev`, o workflow transfere o mesmo arquivo OCI validado para os jobs de assinatura e publicação, acompanhado do SHA-256 do arquivo e do ID da imagem. O artefato de transferência tem retenção de sete dias.

O job de publicação verifica a assinatura, o checksum e o ID antes de autenticar no GHCR com o `GITHUB_TOKEN` e a permissão `packages: write`. A imagem recebe uma tag que identifica o commit, a execução e sua tentativa, no formato `sha-<commit>-run-<run-id>-<attempt>`. O digest retornado pelo registro é disponibilizado como saída do job e como artefato de metadados.

Um job independente utiliza apenas `contents: read` e `packages: read` para verificar a assinatura da imagem no GHCR e buscá-la pelo digest em um novo runner. Ele confere o ID da imagem e executa `scripts/validate-image.sh`. Pull requests executam a validação da construção, enquanto a publicação e as assinaturas de desenvolvimento ocorrem no evento de push para `dev`.

## Assinaturas keyless com Cosign e Sigstore

O pipeline usa o instalador oficial do Cosign v4.1.4, fixado por SHA de commit, que instala o Cosign v3.1.5. Existem duas assinaturas em pontos diferentes do fluxo. A primeira protege os bytes do arquivo OCI durante a transferência entre jobs. A segunda vincula a identidade do workflow ao digest disponibilizado pelo GHCR.

```mermaid
flowchart TD
    Build[Build e validação] --> Archive[Arquivo OCI + checksum + ID]
    Archive --> SignArchive[Cosign sign-blob]
    SignArchive --> VerifyArchive[Cosign verify-blob]
    VerifyArchive --> Publish[Publicação no GHCR]
    Publish --> Digest[Referência por digest]
    Digest --> SignImage[Cosign sign]
    SignImage --> VerifyImage[Cosign verify]
    VerifyImage --> Pull[Pull por digest e validação do runtime]
```

Os jobs de assinatura usam `id-token: write` para obter um token OIDC do GitHub. O Fulcio emite um certificado temporário vinculado à identidade do workflow, e o Sigstore registra a assinatura no log de transparência Rekor. O certificado, a assinatura e a prova de inclusão são disponibilizados nos bundles Sigstore. Nenhuma chave privada permanente do Cosign é configurada.

| Job | Permissões | Verificação ou saída |
|---|---|---|
| `container-build` | `contents: read` | OCI, SHA-256, ID e validações de build |
| `sign-archive` | `id-token: write` | Bundle da assinatura do arquivo OCI |
| `publish-image` | `packages: write` | Verificação da assinatura do arquivo, checksum e ID antes do push |
| `sign-image` | `packages: write`, `id-token: write` | Assinatura do digest publicado no GHCR e bundle |
| `verify-published-image` | `contents: read`, `packages: read` | Verificação da assinatura no registry, pull por digest e runtime |

### Política de identidade

Os verificadores exigem a identidade exata do workflow e o emissor OIDC do GitHub:

```text
Identidade: https://github.com/LuizArtur29/devops-playground/.github/workflows/container-build.yml@refs/heads/dev
Emissor:    https://token.actions.githubusercontent.com
```

O workflow usa `EXPECTED_SIGNER_IDENTITY` e `EXPECTED_SIGNER_ISSUER` para declarar essa política. A variável `COSIGN_OIDC_ISSUER` é reservada pelo Cosign para configurar o serviço de identidade. A primeira execução de assinatura falhou ao definir esse nome junto à configuração padrão de assinatura, interrompendo o pipeline antes da publicação. Os verificadores agora recebem a identidade e o emissor esperados diretamente pelos argumentos de verificação.

No job de publicação, uma falha de `cosign verify-blob` bloqueia o push. O job também testa a rejeição de uma identidade `refs/heads/main` e de um arquivo com conteúdo substituído. Após a publicação, outro runner verifica a assinatura pelo digest e testa a rejeição da identidade incorreta antes de baixar a imagem.

### Comandos de verificação

Para verificar o arquivo OCI com seu bundle baixado dos artefatos da CI:

```bash
cosign verify-blob \
  --bundle archive.sigstore.json \
  --certificate-identity 'https://github.com/LuizArtur29/devops-playground/.github/workflows/container-build.yml@refs/heads/dev' \
  --certificate-oidc-issuer 'https://token.actions.githubusercontent.com' \
  helpdesk-api.tar
```

Para verificar a assinatura no GHCR, use a referência completa disponibilizada em `image-reference.txt` e, caso necessário, autentique-se no registry com acesso de leitura ao pacote:

```bash
cosign verify \
  --certificate-identity 'https://github.com/LuizArtur29/devops-playground/.github/workflows/container-build.yml@refs/heads/dev' \
  --certificate-oidc-issuer 'https://token.actions.githubusercontent.com' \
  "$(cat image-reference.txt)"
```

Os artefatos `cosign-archive-signature-<run-id>` e `cosign-image-signature-<run-id>` contêm os bundles de assinatura. O artefato `cosign-verification-<run-id>` contém o resultado JSON da verificação independente da imagem. A retenção desses artefatos é de 14 dias.

O fluxo usa os serviços públicos do Sigstore. Os registros de transparência incluem os metadados públicos da identidade e da assinatura. A verificação exige a correspondência do certificado, da identidade e da prova do log.

Referências: [Sigstore CI Quickstart](https://docs.sigstore.dev/quickstart/quickstart-ci/), [Signing Blobs](https://docs.sigstore.dev/cosign/signing/signing_with_blobs/) e [Signing Containers](https://docs.sigstore.dev/cosign/signing/signing_with_containers/).

### Validação no GitHub Actions em 21 de dezembro de 2026

As [PRs #36](https://github.com/LuizArtur29/devops-playground/pull/36) e [#37](https://github.com/LuizArtur29/devops-playground/pull/37) registram a implantação e a correção da configuração de assinatura. A primeira [execução](https://github.com/LuizArtur29/devops-playground/actions/runs/50810027240) foi interrompida na assinatura do arquivo, antes da publicação. A [execução 50811322574](https://github.com/LuizArtur29/devops-playground/actions/runs/50811322574) concluiu todos os cinco jobs.

| Controle | Resultado observado |
|---|---|
| Assinatura do arquivo OCI e verificação antes do push | Aprovadas |
| Certificado de workflow da branch `main` | Identidade rejeitada pelo Cosign |
| Arquivo com conteúdo substituído | Assinatura inválida, rejeitada pelo Cosign |
| Assinatura e verificação independente do digest no GHCR | Aprovadas |
| Pull por digest e `validate-image.sh` | Aprovados |

O digest confirmado na execução foi:

```text
ghcr.io/luizartur29/devops-playground/helpdesk-api@sha256:80ce1e0d7dbc850d0b641b7e1a06ce40a56ba369b7724abcf18b18292b46765b
```

Os dois bundles foram baixados e inspecionados. Os certificados emitidos pelo Fulcio tinham validade de dez minutos, com a URI esperada do workflow no SAN. Cada bundle continha prova de inclusão no Rekor e um timestamp RFC 3161.

| Bundle | Índice do registro Rekor | Tipo de registro |
|---|---:|---|
| `archive.sigstore.json` | 4528040137 | `hashedrekord` |
| `image.sigstore.json` | 4528044515 | `dsse` |

O relatório `cosign-verification.json` registrou a verificação bem-sucedida do mesmo digest publicado. Os bundles e metadados da execução podem ser consultados nos artefatos da página do workflow durante seu período de retenção.

### Attestation SPDX do SBOM

O job `sign-image` baixa o artefato `wolfi-supply-chain-<run-id>` da mesma execução. Ele usa o `sbom/sbom-x86_64.spdx.json` gerado pelo apko para a imagem `amd64`. O Cosign cria e assina uma declaração in-toto com o digest do manifesto publicado no campo `subject` e o SBOM original como `predicate`, do tipo `https://spdx.dev/Document`.

```bash
cosign attest --yes \
  --type spdxjson \
  --predicate sbom-x86_64.spdx.json \
  --bundle sbom-attestation.sigstore.json \
  "$IMAGE_REFERENCE"
```

O job `verify-published-image` consulta a attestation no GHCR com acesso de leitura e usa a mesma política de identidade das assinaturas. Ele exige que pelo menos uma declaração verificada contenha o tipo SPDX, o digest publicado e um predicado JSON igual ao SBOM do build. A comparação ignora a formatação e a ordem das chaves, preservando a comparação do conteúdo. Essa etapa precisa passar para que o workflow prossiga ao pull e à validação do runtime.

```bash
cosign verify-attestation \
  --type spdxjson \
  --check-claims=true \
  --certificate-identity 'https://github.com/LuizArtur29/devops-playground/.github/workflows/container-build.yml@refs/heads/dev' \
  --certificate-oidc-issuer 'https://token.actions.githubusercontent.com' \
  "$IMAGE_REFERENCE"
```

O artefato `cosign-sbom-attestation-<run-id>` contém o bundle assinado. O artefato `cosign-sbom-verification-<run-id>` contém a saída do verificador e a declaração in-toto selecionada, já decodificada. Ambos têm retenção de 14 dias.

### Proveniência do build

Nos pushes em `dev`, o workflow cria uma attestation independente com o predicado [SLSA Build Provenance v1](https://slsa.dev/spec/v1.2/build-provenance). O SBOM informa os componentes da imagem. A proveniência registra o commit, os parâmetros, as ferramentas e a execução que a produziu.

1. `container-build` exporta a arquitetura, o modo efetivo do lockfile e as referências das ferramentas usadas por `build-image.sh`. O gerador confere o commit do checkout contra `GITHUB_SHA` e grava `build-provenance.json` no artefato `wolfi-supply-chain-<run-id>`.
2. `publish-image` verifica a assinatura e o SHA-256 do tar OCI, confere esse mesmo SHA-256 nos subprodutos da proveniência e disponibiliza o checksum do predicado. O push fornece a referência imutável `ghcr.io/<owner>/<repo>/helpdesk-api@sha256:<digest>`.
3. `sign-image` confere o checksum do predicado e usa `cosign attest --type slsaprovenance1` com a referência imutável. O Cosign vincula o digest do **manifesto publicado** ao campo `subject[].digest.sha256` da declaração in-toto. O checksum do **arquivo tar** permanece em `predicate.runDetails.byproducts`, junto aos checksums do lockfile e dos SBOMs.
4. `verify-published-image`, com acesso de leitura, usa a política de identidade do workflow em `dev` e do emissor OIDC do GitHub. Exige o tipo `https://slsa.dev/provenance/v1`, o digest publicado, o predicado original e o commit esperado. A verificação precisa passar antes de baixar e testar a imagem.

O bundle assinado fica em `cosign-provenance-attestation-<run-id>`. A saída do Cosign e a declaração in-toto verificada ficam em `cosign-provenance-verification-<run-id>`, com retenção de 14 dias para ambos os artefatos.

#### Tipo de build Wolfi

O tipo de build abrange o empacotamento do Help Desk API com Maven, Melange e apko para `amd64`. Os parâmetros externos registram o repositório, a ref e o evento. Os parâmetros internos registram o workflow, seu commit, a arquitetura e o modo de lockfile. As dependências resolvidas registram o commit de origem e os digests das imagens Wolfi, Melange e apko usadas pelo script. A lista cobre essas entradas conhecidas e os hashes dos principais subprodutos.

#### Builder GitHub Actions

O builder identificado é o job `container-build` do workflow `Container Build CI`, executado em um runner GitHub-hosted `ubuntu-24.04`. A confiança inclui o runner, o workflow do repositório e os jobs que verificam o tar e assinam o predicado. `runDetails.metadata.invocationId` aponta para a tentativa que gerou o predicado. Em uma reexecução parcial, o predicado pode manter a tentativa original enquanto a assinatura ou a verificação ocorre em uma tentativa posterior. O projeto usa o formato SLSA v1 sem reivindicar um nível SLSA.

#### Verificação por digest

Com o Cosign instalado, use o valor de `image-reference.txt` do artefato de publicação como `IMAGE_REFERENCE`. A verificação do workflow também compara o predicado retornado com o original, disponível no artefato do build.

```bash
cosign verify-attestation \
  --type slsaprovenance1 \
  --check-claims=true \
  --certificate-identity 'https://github.com/LuizArtur29/devops-playground/.github/workflows/container-build.yml@refs/heads/dev' \
  --certificate-oidc-issuer 'https://token.actions.githubusercontent.com' \
  "$IMAGE_REFERENCE"
```

#### Validação local

O build Docker em modo `regenerate` e o validador de runtime passaram. O gerador registrou os checksums do tar, do lockfile e dos dois SBOMs produzidos. Com o manifesto extraído da imagem local, o Cosign assinou e verificou a attestation em um bundle local usando uma chave descartável. O Cosign rejeitou o manifesto alterado. Os testes do workflow também confirmaram a rejeição de checksum, digest, tipo, predicado ou commit divergente e de saída vazia ou falha do Cosign. A execução keyless com GitHub OIDC e GHCR será validada em um push futuro em `dev`.

---

# 26. Próximo experimento: JRE vs JRE Base

A imagem atual utiliza:

```text
openjdk-21-jre
```

O próximo experimento planejado é comparar com:

```text
openjdk-21-jre-base
```

A comparação deve avaliar:

- tamanho final;
- dependências instaladas;
- compatibilidade com Spring Boot;
- inicialização da aplicação;
- bibliotecas ausentes;
- impacto operacional;
- superfície de ataque;
- benefícios reais de redução.

A mudança não deve ser adotada somente com base no tamanho.

Primeiro é necessário comprovar que o runtime reduzido atende completamente às necessidades da aplicação.

---

# 27. Próximas etapas de supply chain e CI

Etapas da supply chain:

- [x] Criar `.github/workflows/container-build.yml` para build e validação em runner limpo com `contents: read`.
- [x] Gerar chave temporária de teste e excluir a chave privada dos arquivos versionados e artefatos publicados.
- [x] Executar `build-image.sh` e `validate-image.sh` na CI.
- [x] Publicar e conferir os artefatos de SBOM e lockfile.
- [x] Integrar Trivy e coletar o relatório SARIF de baseline.
- [ ] Separar processo de atualização de dependências de builds que devem usar dependências aprovadas.
- [ ] Revisar resultados do Trivy e definir uma política de severidade para o security gate.
- [x] Implementar assinaturas keyless Cosign do arquivo OCI antes da publicação e da imagem no GHCR com verificação da identidade do workflow.
- [ ] Integrar attestations às imagens de release.
- [x] Implementar a publicação da imagem OCI validada no GHCR e a verificação por digest em um runner independente.
- [x] Implementar a attestation do SBOM SPDX vinculada ao digest publicado, com verificação independente.
- [x] Implementar a proveniência do build vinculada ao digest publicado, com verificação independente.
- [ ] Fazer a comparação controlada entre `openjdk-21-jre` e `openjdk-21-jre-base` com os mesmos testes.

Fluxo alvo:

```text
GitHub Actions
  ├── testes Java
  ├── build-image.sh
  │     ├── Wolfi + Maven
  │     ├── Melange -> APK
  │     └── apko -> OCI
  ├── validate-image.sh
  ├── SBOM + análise de vulnerabilidades
  ├── push em dev: OCI validada -> assinatura do arquivo -> verificação do arquivo
  │     -> GHCR -> assinatura do digest + attestations de SBOM e proveniência
  │     -> verificação da assinatura e das attestations -> pull por digest
  └── release: attestations e política de promoção (futuro)
```

---

# 28. Objetivo educacional

A arquitetura foi construída de forma incremental para permitir compreender cada etapa da supply chain, em vez de utilizar uma imagem pronta que abstraia todo o processo.

Os principais conceitos praticados até aqui são:

```text
image digest pinning
package version pinning
Maven Wrapper
checksum verification
minimal build context
Wolfi
Melange
APK packaging
package signing
SBOM
apko
lockfiles
OCI images
non-root containers
minimal runtimes
attack surface reduction
reproducible builds (objetivo em evolução)
```

O foco não é apenas produzir uma imagem menor.

O objetivo é construir um pipeline mais compreensível, auditável, reproduzível e seguro, mantendo clareza sobre a função de cada componente.
