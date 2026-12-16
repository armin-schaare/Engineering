// Self-hosted Renovate for every project under <group> that has opted in.
// The tokens and the GPG key come from CI/CD variables of the runner project;
// host rules that only name credential variables go in .gitlab-ci.yml.
module.exports = {
  // The endpoint comes from the job (RENOVATE_ENDPOINT), so this file also
  // validates outside CI.
  platform: 'gitlab',

  // The service account sees the whole group, so discovery is narrowed twice:
  // to the group, and to projects carrying the opt-in topic.
  autodiscover: true,
  autodiscoverFilter: ['<group>/**'],
  autodiscoverTopics: ['renovate'],

  // The opt-in: a project's own Renovate config is the switch. No onboarding
  // MRs; a project without a config costs one API call per run.
  onboarding: false,
  requireConfig: 'required',
  optimizeForDisabled: true,

  // The service account's name and noreply email: projects whose push rule
  // checks the committer reject any other author, and the GPG key whose
  // public half is on that account (RENOVATE_GIT_PRIVATE_KEY) carries this UID.
  gitAuthor: '<service-account-name> <service-account-noreply-email>',

  // Track every MR of a project, not only the current bot user's. With gitAuthor
  // set, Renovate's MR cache never notices a change of bot user, so the MRs of an
  // earlier identity go stale in it; one closed while its branch remains ends
  // every run of its project with repository-changed.
  ignorePrAuthor: true,
  // After a change of bot user, list the earlier identities' commit emails here,
  // so their branches still count as Renovate's own and keep being rebased:
  // gitIgnoredAuthors: ['<earlier-bot-noreply-email>'],

  repositoryCache: 'enabled',

  // Docker Hub answers an anonymous tag listing with 403 from page 11 on. renovate/renovate has
  // more tags than that, so a full listing fails and Renovate falls back to the registry API,
  // which carries no release dates; the release age then holds every update forever. Ten pages
  // hold the newest 1000 tags with their dates.
  dockerMaxPages: 10,
};
