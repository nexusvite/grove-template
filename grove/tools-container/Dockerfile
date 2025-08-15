# A dockerfile to build a container that has terraform, aws-cli, kubectl, helm, and tutor
FROM docker:24
COPY --from=docker/buildx-bin:latest /buildx /usr/libexec/docker/cli-plugins/docker-buildx

ARG TOFU_VERSION
ARG GITLAB_TOFU_IMAGES_VERSION
ARG KUBECTL_VERSION
ARG HELM_VERSION
ARG VELERO_VERSION

ARG USERNAME=grove
ARG USER_UID=1000
ARG USER_GID=$USER_UID

RUN apk add --no-cache --update \
    bash \
    build-base \
    ca-certificates \
    curl \
    git \
    jq \
    libffi-dev \
    rsync \
    python3 \
    python3-dev \
    py3-pip \
    bind-tools \
    findutils \
    openssl \
    idn2-utils

RUN ( curl -sLo tofu.zip "https://github.com/opentofu/opentofu/releases/download/v${TOFU_VERSION}/tofu_${TOFU_VERSION}_linux_amd64.zip" && \
    unzip tofu.zip && \
    rm tofu.zip && \
    mv ./tofu /usr/local/bin/tofu \
    ) && tofu --version

RUN curl -L "https://gitlab.com/components/opentofu/-/raw/${GITLAB_TOFU_IMAGES_VERSION}/src/gitlab-tofu.sh" -o /usr/local/bin/gitlab-tofu \
    && chmod +x /usr/local/bin/gitlab-tofu

RUN curl -L "https://storage.googleapis.com/kubernetes-release/release/${KUBECTL_VERSION}/bin/linux/amd64/kubectl" -o /usr/local/bin/kubectl \
    && chmod +x /usr/local/bin/kubectl

RUN ( curl -sLo helm.tar.gz "https://get.helm.sh/helm-${HELM_VERSION}-linux-amd64.tar.gz" \
    && tar -xvf helm.tar.gz \
    && rm helm.tar.gz \
    && mv ./linux-amd64/helm /usr/local/bin/helm \
    ) && helm version

RUN curl -o aws-iam-authenticator https://amazon-eks.s3.us-west-2.amazonaws.com/1.19.6/2021-01-05/bin/linux/amd64/aws-iam-authenticator \
    && chmod +x ./aws-iam-authenticator \
    && mv aws-iam-authenticator /usr/local/bin/aws-iam-authenticator \
    && aws-iam-authenticator help

RUN (curl -sLo velero.tar.gz "https://github.com/vmware-tanzu/velero/releases/download/${VELERO_VERSION}/velero-${VELERO_VERSION}-linux-amd64.tar.gz" \
    && tar -xvf velero.tar.gz \
    && rm velero.tar.gz \
    && mv ./velero-${VELERO_VERSION}-linux-amd64/velero /usr/local/bin/velero \
    ) && velero help

COPY scripts/grove.sh /usr/local/bin/grove
RUN chmod +x /usr/local/bin/grove

RUN addgroup -g $USER_GID $USERNAME \
    && adduser --disabled-password --gecos "" --ingroup $USERNAME --uid $USER_UID $USERNAME

RUN echo -n > "/home/${USERNAME}/.terraformrc"

COPY requirements.txt requirements.txt
RUN pip3 install -r requirements.txt --break-system-packages

USER $USERNAME

CMD bash
