# Batch redeployment

## Use cases

1. Continuous delivery.
2. Mass config update.
3. Upgrades (not covered by this discovery).

## Current state

Currently, we are:

1. Generating our deployment pipeline in [Grove] with the [generate-tutor-stage.rb] script. We are generating them once we add a commit to the default branch.
   Instance deployments need manual confirmation.
2. Hosting our customized Open edX branches (e.g. [opencraft-release/koa.3]) on GitHub.
3. Using [grove-images] to build Open edX images for specific branches. We can keep either the building processes there or integrate them with [Grove]. This discovery assumes the latter.
4. Using [Grove] to deploy instances.

[generate-tutor-stage.rb]: https://gitlab.com/opencraft/dev/grove/-/blob/10e7c4c95e039d4b1dcd0948404a96c07346606c/gitlab-ci/generate-tutor-stage.rb
[opencraft-release/koa.3]: https://github.com/open-craft/edx-platform/tree/opencraft-release/koa.3

## Proposed solution

1. We will be running multiple releases, so we need to define prefixes for the instance redeployment.
2. We want to automatically redeploy all instances with a custom branch. We can use [the GitHub push webhook] for announcing the changes.
   The webhook will be sent from all of our custom Open edX repositories when we push new commits to the branch. It also [needs to be secured].
3. The webhook will pass the following arguments that alter the deployment behavior:
   1. Prefixes for the pipeline generator. It would apply `when: on_success` to the instances that use a specified branch or have a specific prefix.
   2. Configurations to update.

```mermaid
graph TB
subgraph Continuous Delivery
   GH[(GitHub Repository)] --> GH1(Send a webhook with:<br/> 1. Repository<br/> 2. Branch name)
end
subgraph Batch Redeployments
   GC[(Grove Console)] --> GC1(Send a webhook with:<br/> 1.Repository <br/> 2. Branch name prefix<br/> 3. Optional configurations to update)
end
GH1 --> G[(Grove)]
GC1 --> G
G --> G1(Build the base image)
G1 --> T1(Disable Terraform state lock)
T1 --> T2(Terraform init)
T2 --> T3(Terraform plan)
T3 --> T4(Terraform apply)
T4 --> G2(Generate a pipeline for each specified instance)
G2 --> I11(Update configurations)
G2 --> I21(Update configurations)
G2 --> I31(Update configurations)
subgraph Instance 3
   I31 --> I32(Redeploy instances)
end
subgraph Instance 2
   I21 --> I22(Redeploy instances)
end
subgraph Instance 1
   I11 --> I12(Redeploy instances)
end
```

[the GitHub push webhook]: https://docs.github.com/en/developers/webhooks-and-events/webhooks/webhook-events-and-payloads#push
[needs to be secured]: https://docs.github.com/en/developers/webhooks-and-events/webhooks/securing-your-webhooks

## Next steps

### Common image builder in [Grove]

We have created [grove-images] for [building the Tutor image]. However, [it's using tutor-openedx], which [is deprecated].
As we have already implemented this functionality in [Grove], it is redundant.

[We will need a custom Open edX image for most instances]. We are using [grove-images] for [building Open edX images].
It is a relatively simple job, so we should:

1. Add image building step to the [Grove] CI. It will build a common vanilla image from the redeployed branch.
   Other instances will be reusing it as a cache to optimize the build process.
   1. Optional extension - build an image with pre-defined XBlocks that we want to install for all instances.
2. Archive the [grove-images] repository.

As we have [added the BuildKit support to the Tutor], building common images will significantly optimize further builds.
If no changes are introduced to the image, it reduces the build time from [42 minutes] to [4 minutes].

When the instance requires:

1. Custom dependencies - they are installed as step `10/10` of the `python-requirements` part.
2. Custom theme - compiling it is the last meaningful step of the build process. It takes around [3 minutes] for our [simple-theme].
3. Custom translations - they are compiled before the theme. It should increase the build time by a minute.

[We will need a custom Open edX image for most instances]: https://docs.tutor.overhang.io/configuration.html#custom-open-edx-docker-image
[building the Tutor image]: https://gitlab.com/opencraft/dev/grove-images/-/tree/main/tutor-dind
[building Open edX images]: https://gitlab.com/opencraft/dev/grove-images/-/tree/main/tutor-images
[it's using tutor-openedx]: https://gitlab.com/opencraft/dev/grove-images/-/blob/main/tutor-dind/Dockerfile#L7
[is deprecated]: https://pypi.org/project/tutor-openedx/
[added the BuildKit support to the Tutor]: (https://github.com/overhangio/tutor/pull/500)
[42 minutes]: https://gitlab.com/opencraft/dev/grove-development/-/jobs/1729492066
[4 minutes]: https://gitlab.com/opencraft/dev/grove-development/-/jobs/1729768377
[3 minutes]: https://gitlab.com/opencraft/dev/grove-development/-/jobs/1729492066#L232

### Parallelize the builds

We want to redeploy all instances as quickly as possible. Therefore, we need to optimize the redeployment process.
There are different things we could do to parallelize these builds if needed. We can:

1. Run an [AWS EKS cluster] with GitLab Runners that use [the Kubernetes executor]. It would simplify the setup, but:
   1. We should create a separate cluster because [we're exposing the Docker socket], which is not suitable for production environments. It could significantly increase the costs.
   2. it looks like [docker-in-docker is not well-supported]. It might require a deeper investigation.
2. [Set up AWS EC2 Autoscaling]. It could be a bit harder to set up with Terraform than the previous point.
3. Look for another solution for scaling GitLab runners.

[AWS EKS cluster]: https://docs.aws.amazon.com/eks/latest/userguide/what-is-eks.html
[the Kubernetes executor]: https://docs.gitlab.com/runner/executors/kubernetes.html
[we're exposing the Docker socket]: https://docs.gitlab.com/runner/executors/kubernetes.html#exposing-varrundockersock
[docker-in-docker is not well-supported]: https://docs.gitlab.com/runner/executors/kubernetes.html#using-dockerdind
[Set up AWS EC2 Autoscaling]: https://docs.gitlab.com/runner/configuration/runner_autoscale_aws/

### Cancelling deployments

There are some cases when we would like to cancel the scheduled/running deployment. For example:

1. We have discovered a bug in the merged PR, so redeploying instances would break them.
2. The introduced change requires a configuration update for all related instances.
   To perform such a redeployment, we will cancel the CD pipelines.
3. Then, we will request the redeployment from the console, providing optional configurations to update.

Therefore, we need a convenient way to cancel the deployments. We don't want to do it manually for each instance.
As GitLab [doesn't support cascade parent/child pipeline cancellation], we should look for an alternative way. We should use the following solution:

1. [List pipeline jobs] through the GitLab API.
2. [Cancel each of them].

We need to consider whether it would be more suitable to implement this in:

1. The CI (used as a trigger) - this way we will keep the GitLab-specific logic in [Grove].
2. The console backend - this will simplify the CI, and potentially provide more flexibility.

[doesn't support cascade parent/child pipeline cancellation]: https://gitlab.com/gitlab-org/gitlab/-/issues/273378
[List pipeline jobs]: https://docs.gitlab.com/ee/api/jobs.html#list-pipeline-jobs
[Cancel each of them]: https://docs.gitlab.com/ee/api/pipelines.html#cancel-a-pipelines-jobs

### Instance-specific configuration

It is going to be a part of [BB-4779].

[BB-4779]: https://tasks.opencraft.com/browse/BB-4779

[grove-images]: https://gitlab.com/opencraft/dev/grove-images
[Grove]: https://gitlab.com/opencraft/dev/grove
