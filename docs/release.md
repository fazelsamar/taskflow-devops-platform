# Following a release

[Overview](../README.md) · [Platform notes](platform.md)

## A frontend-only change

The original lab history contains four automated GitOps updates. One changed both image tags. The next three changed only the frontend tag. This matters when debugging a release because the API and UI can run images built from different commits.

1. In the [application pipeline](../app/.gitlab-ci.yml), a change under `front/` selects the frontend quality job. It installs from the lock file, lints, runs tests with coverage and builds the UI. A pipeline definition change selects both components.
2. On the default branch, the SonarQube job waits for its quality gate. The image job depends on that analysis. Failed analysis blocks the image build.
3. Rootless BuildKit publishes the image under the full application commit SHA. A dotenv artifact carries its tag to the release job.
4. With `GITOPS_DEPLOY_ENABLED=true`, the release job clones the target repository and edits [the release values](../gitops/charts/taskflow/values/production.yaml). Missing component artifacts leave the other tag untouched. A resource group serializes writers, and an unchanged file produces no commit.
5. The [Argo CD project](../gitops/argocd/project.yaml) scopes repository and namespace access. Its [Application](../gitops/argocd/applications/taskflow-production.yaml) tracks the GitOps main branch with automated sync, self-healing and pruning.

The lab's archived backend test report recorded 17 passing tests and 519 of 600 lines covered (86.5%). Those figures refer to the original application run. The public checks cover configuration consistency.

## How to adapt the layout

The paths below are relative to the original separate repositories. Copying these files to GitHub does not activate a GitLab runner or start a deployment.

| Original root | Configuration needed |
|---|---|
| [app](../app/) | Supply the corresponding application source, dependency locks and tests. Configure the GitLab runner, Nexus endpoints and SonarQube projects. |
| [gitops](../gitops/) | Put the chart at `charts/taskflow` on the target branch. Set the same Git URL in the CI job, its netrc host, the Argo CD project and the Application. |
| [platform](../platform/) | Prepare hosts, DNS, registry mirrors, storage and cluster add-ons. Review [the deployment boundaries](platform.md). |

Keep the write token scoped to the GitOps repository. Supply `GITOPS_USERNAME`, `GITOPS_TOKEN`, `NEXUS_PASSWORD`, `SONAR_BACKEND_TOKEN` and `SONAR_FRONTEND_TOKEN` through protected CI variables. Use separate pull credentials for Kubernetes. Review the Runner's trust boundary before allowing untrusted merge requests.

## Deployment and rollback

Use your own registry, two valid image tags and DNS names. Provision `nexus-registry-auth` and `taskflow-runtime` in the destination namespace through your secret management process. The application references `DATABASE_URL`, `POSTGRES_DB`, `POSTGRES_USER`, `POSTGRES_PASSWORD` and `REDIS_PASSWORD`. The chart expects the selected ingress or gateway controllers, VPA CRDs and a working `ceph-block` storage class.

For an image regression, restore the previous component tag in Git and review the diff before merging. Watch the Argo CD sync status, rollout readiness and application health. A direct Deployment edit would be reversed by self-healing. Verify database compatibility separately before reverting an image.
