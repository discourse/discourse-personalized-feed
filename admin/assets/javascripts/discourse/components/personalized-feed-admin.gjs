import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { fn } from "@ember/helper";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import { service } from "@ember/service";
import AdminConfigAreaEmptyList from "discourse/admin/components/admin-config-area-empty-list";
import Form from "discourse/components/form";
import { ajax } from "discourse/lib/ajax";
import { popupAjaxError } from "discourse/lib/ajax-error";
import { eq } from "discourse/truth-helpers";
import DButton from "discourse/ui-kit/d-button";
import DPageSubheader from "discourse/ui-kit/d-page-subheader";
import { i18n } from "discourse-i18n";

export default class PersonalizedFeedAdmin extends Component {
  @service dialog;
  @service toasts;

  @tracked refreshedData;
  @tracked analyzing = false;
  @tracked mergeTargets = {};
  @tracked editingInterestId;
  @tracked editInterestData;
  @tracked editingEditorialSourceId;
  @tracked editEditorialSourceData;

  @tracked newInterest = { name: "", query: "" };
  @tracked
  newEditorialSource = {
    name: "",
    kind: "staff",
    group_id: null,
    weight: 40,
  };

  get data() {
    return this.refreshedData ?? this.args.data;
  }

  async request(url, options = {}) {
    try {
      const response = await ajax(url, options);
      if (response) {
        this.refreshedData = response;
      }
      return response;
    } catch (error) {
      popupAjaxError(error);
      throw error;
    }
  }

  @action
  async analyze() {
    this.analyzing = true;
    try {
      await this.request("/admin/personalized-feed/analyze.json", {
        type: "POST",
      });
      this.toasts.success({
        data: { message: i18n("personalized_feed.admin.analysis_queued") },
      });
    } finally {
      this.analyzing = false;
    }
  }

  @action
  async refreshDashboard() {
    await this.request("/admin/personalized-feed.json");
  }

  @action
  async createInterest(data) {
    await this.request("/admin/personalized-feed/interests.json", {
      type: "POST",
      data,
    });
    this.newInterest = { name: "", query: "" };
  }

  @action
  beginEditInterest(interest) {
    this.editingInterestId = interest.id;
    this.editInterestData = {
      name: interest.name,
      query: interest.query,
      status: interest.status,
    };
  }

  @action
  cancelEditInterest() {
    this.editingInterestId = null;
    this.editInterestData = null;
  }

  @action
  async saveInterest(data) {
    await this.request(
      `/admin/personalized-feed/interests/${this.editingInterestId}.json`,
      { type: "PUT", data }
    );
    this.cancelEditInterest();
  }

  @action
  toggleInterest(interest) {
    return this.request(
      `/admin/personalized-feed/interests/${interest.id}.json`,
      {
        type: "PUT",
        data: {
          name: interest.name,
          query: interest.query,
          status: interest.status === "active" ? "paused" : "active",
        },
      }
    );
  }

  @action
  deleteInterest(interest) {
    this.dialog.confirm({
      message: i18n("personalized_feed.admin.interests.confirm_delete", {
        name: interest.name,
      }),
      didConfirm: async () => {
        await this.request(
          `/admin/personalized-feed/interests/${interest.id}.json`,
          { type: "DELETE" }
        );
        this.refreshedData = await ajax("/admin/personalized-feed.json");
      },
    });
  }

  @action
  reviewProposal(proposal, actionName) {
    return this.request(
      `/admin/personalized-feed/proposals/${proposal.id}.json`,
      {
        type: "PUT",
        data: {
          action_name: actionName,
          name: proposal.name,
          query: proposal.query,
          interest_id: this.mergeTargets[proposal.id],
        },
      }
    );
  }

  @action
  selectMergeTarget(proposal, event) {
    this.mergeTargets = {
      ...this.mergeTargets,
      [proposal.id]: event.target.value,
    };
  }

  @action
  async createEditorialSource(data) {
    await this.request("/admin/personalized-feed/editorial-sources.json", {
      type: "POST",
      data,
    });
    this.newEditorialSource = {
      name: "",
      kind: "staff",
      group_id: null,
      weight: 40,
    };
  }

  @action
  beginEditEditorialSource(source) {
    this.editingEditorialSourceId = source.id;
    this.editEditorialSourceData = {
      name: source.name,
      kind: source.kind,
      group_id: source.group_id,
      weight: source.weight,
      enabled: source.enabled,
    };
  }

  @action
  cancelEditEditorialSource() {
    this.editingEditorialSourceId = null;
    this.editEditorialSourceData = null;
  }

  @action
  async saveEditorialSource(data) {
    await this.request(
      `/admin/personalized-feed/editorial-sources/${this.editingEditorialSourceId}.json`,
      { type: "PUT", data }
    );
    this.cancelEditEditorialSource();
  }

  @action
  toggleEditorialSource(source) {
    return this.request(
      `/admin/personalized-feed/editorial-sources/${source.id}.json`,
      { type: "PUT", data: { ...source, enabled: !source.enabled } }
    );
  }

  @action
  deleteEditorialSource(source) {
    this.dialog.confirm({
      message: i18n("personalized_feed.admin.editorial.confirm_delete", {
        name: source.name,
      }),
      didConfirm: async () => {
        await this.request(
          `/admin/personalized-feed/editorial-sources/${source.id}.json`,
          { type: "DELETE" }
        );
        this.refreshedData = await ajax("/admin/personalized-feed.json");
      },
    });
  }

  <template>
    <DPageSubheader
      @titleLabel={{i18n "personalized_feed.admin.title"}}
      @descriptionLabel={{i18n "personalized_feed.admin.description"}}
    >
      <:actions>
        <DButton
          @icon="arrows-rotate"
          @label="personalized_feed.admin.refresh"
          @action={{this.refreshDashboard}}
        />
        <DButton
          @icon="wand-magic-sparkles"
          @label="personalized_feed.admin.analyze"
          @action={{this.analyze}}
          @isLoading={{this.analyzing}}
          class="btn-primary"
        />
      </:actions>
    </DPageSubheader>

    <div class="personalized-feed-admin">
      <section class="personalized-feed-admin__section">
        <h2>{{i18n
            "personalized_feed.admin.metrics.title"
            days=this.data.metrics.window_days
          }}</h2>
        {{#if this.data.metrics.impressions}}
          <p>
            {{i18n
              "personalized_feed.admin.metrics.summary"
              impressions=this.data.metrics.impressions
              clicks=this.data.metrics.clicks
              ctr=this.data.metrics.ctr
              users=this.data.metrics.distinct_users
            }}
          </p>
          <div class="personalized-feed-admin__table-wrap">
            <table class="d-table">
              <thead><tr><th>{{i18n
                      "personalized_feed.admin.metrics.day"
                    }}</th><th>{{i18n
                      "personalized_feed.admin.metrics.impressions"
                    }}</th><th>{{i18n
                      "personalized_feed.admin.metrics.clicks"
                    }}</th><th>{{i18n
                      "personalized_feed.admin.metrics.users"
                    }}</th></tr></thead>
              <tbody>
                {{#each this.data.metrics.daily as |day|}}
                  <tr>
                    <td>{{day.day}}</td>
                    <td>{{day.impressions}}</td>
                    <td>{{day.clicks}}</td>
                    <td>{{day.users}}</td>
                  </tr>
                {{/each}}
              </tbody>
            </table>
          </div>
        {{else}}
          <AdminConfigAreaEmptyList
            @emptyLabel="personalized_feed.admin.metrics.empty"
          />
        {{/if}}
      </section>
      <section class="personalized-feed-admin__section">
        <h2>{{i18n "personalized_feed.admin.proposals.title"}}</h2>
        <p>{{i18n "personalized_feed.admin.proposals.description"}}</p>
        {{#if this.data.proposals.length}}
          <div class="personalized-feed-admin__cards">
            {{#each this.data.proposals as |proposal|}}
              <article class="personalized-feed-admin__card">
                <h3>{{proposal.name}}</h3>
                <p>
                  {{i18n
                    "personalized_feed.admin.proposals.evidence"
                    topics=proposal.topic_count
                    users=proposal.user_count
                  }}
                </p>
                <ul>
                  {{#each proposal.topics as |topic|}}
                    <li><a
                        href="/t/{{topic.slug}}/{{topic.id}}"
                      >{{topic.title}}</a></li>
                  {{/each}}
                </ul>
                <div class="personalized-feed-admin__actions">
                  <DButton
                    @label="personalized_feed.admin.proposals.approve"
                    @action={{fn this.reviewProposal proposal "approve"}}
                    class="btn-primary"
                  />
                  <DButton
                    @label="personalized_feed.admin.proposals.reject"
                    @action={{fn this.reviewProposal proposal "reject"}}
                  />
                  {{#if this.data.interests.length}}
                    <select
                      aria-label={{i18n
                        "personalized_feed.admin.proposals.merge_target"
                      }}
                      {{on "change" (fn this.selectMergeTarget proposal)}}
                    >
                      <option value="">{{i18n
                          "personalized_feed.admin.proposals.choose_interest"
                        }}</option>
                      {{#each this.data.interests as |interest|}}
                        <option value={{interest.id}}>{{interest.name}}</option>
                      {{/each}}
                    </select>
                    <DButton
                      @label="personalized_feed.admin.proposals.merge"
                      @action={{fn this.reviewProposal proposal "merge"}}
                    />
                  {{/if}}
                </div>
              </article>
            {{/each}}
          </div>
        {{else}}
          <AdminConfigAreaEmptyList
            @emptyLabel="personalized_feed.admin.proposals.empty"
          />
        {{/if}}
      </section>

      <section class="personalized-feed-admin__section">
        <h2>{{i18n "personalized_feed.admin.interests.title"}}</h2>
        <p>{{i18n
            "personalized_feed.admin.interests.count"
            count=this.data.limits.active_count
            max=this.data.limits.max_interests
          }}</p>
        <Form
          @data={{this.newInterest}}
          @onSubmit={{this.createInterest}}
          as |form|
        >
          <div class="personalized-feed-admin__form-row">
            <form.Field
              @name="name"
              @title={{i18n "personalized_feed.admin.name"}}
              @type="input"
              @validation="required"
              as |field|
            ><field.Control /></form.Field>
            <form.Field
              @name="query"
              @title={{i18n "personalized_feed.admin.query"}}
              @type="input"
              @validation="required"
              as |field|
            ><field.Control /></form.Field>
            <form.Actions><form.Submit
                @label="personalized_feed.admin.interests.add"
              /></form.Actions>
          </div>
        </Form>
        <div class="personalized-feed-admin__table-wrap">
          <table class="d-table">
            <thead><tr><th>{{i18n "personalized_feed.admin.name"}}</th><th
                >{{i18n "personalized_feed.admin.query"}}</th><th>{{i18n
                    "personalized_feed.admin.status"
                  }}</th><th>{{i18n
                    "personalized_feed.admin.candidates"
                  }}</th><th></th></tr></thead>
            <tbody>
              {{#each this.data.interests as |interest|}}
                <tr>
                  {{#if (eq this.editingInterestId interest.id)}}
                    <td colspan="5">
                      <Form
                        @data={{this.editInterestData}}
                        @onSubmit={{this.saveInterest}}
                        as |form|
                      >
                        <div class="personalized-feed-admin__form-row">
                          <form.Field
                            @name="name"
                            @title={{i18n "personalized_feed.admin.name"}}
                            @type="input"
                            @validation="required"
                            as |field|
                          ><field.Control /></form.Field>
                          <form.Field
                            @name="query"
                            @title={{i18n "personalized_feed.admin.query"}}
                            @type="input"
                            @validation="required"
                            as |field|
                          ><field.Control /></form.Field>
                          <form.Actions><form.Submit /><DButton
                              @label="personalized_feed.admin.cancel"
                              @action={{this.cancelEditInterest}}
                            /></form.Actions>
                        </div>
                      </Form>
                    </td>
                  {{else}}
                    <td>{{interest.name}}</td><td>{{interest.query}}</td><td
                    >{{interest.status}}</td><td
                    >{{interest.candidate_count}}</td>
                    <td class="personalized-feed-admin__actions">
                      <DButton
                        @icon="pencil"
                        @title="personalized_feed.admin.interests.edit"
                        @action={{fn this.beginEditInterest interest}}
                      />
                      <DButton
                        @translatedLabel={{if
                          (eq interest.status "active")
                          (i18n "personalized_feed.admin.interests.pause")
                          (i18n "personalized_feed.admin.interests.resume")
                        }}
                        @action={{fn this.toggleInterest interest}}
                      />
                      <DButton
                        @icon="trash-can"
                        @title="personalized_feed.admin.interests.delete"
                        @action={{fn this.deleteInterest interest}}
                        class="btn-danger"
                      />
                    </td>
                  {{/if}}
                </tr>
              {{/each}}
            </tbody>
          </table>
        </div>
      </section>

      <section class="personalized-feed-admin__section">
        <h2>{{i18n "personalized_feed.admin.editorial.title"}}</h2>
        <p>{{i18n "personalized_feed.admin.editorial.description"}}</p>
        <Form
          @data={{this.newEditorialSource}}
          @onSubmit={{this.createEditorialSource}}
          as |form|
        >
          <div class="personalized-feed-admin__form-row">
            <form.Field
              @name="name"
              @title={{i18n "personalized_feed.admin.name"}}
              @type="input"
              @validation="required"
              as |field|
            ><field.Control /></form.Field>
            <form.Field
              @name="kind"
              @title={{i18n "personalized_feed.admin.editorial.kind"}}
              @type="select"
              @validation="required"
              as |field|
            >
              <field.Control @includeNone={{false}} as |select|>
                <select.Option @value="staff">{{i18n
                    "personalized_feed.admin.editorial.staff"
                  }}</select.Option>
                <select.Option @value="group">{{i18n
                    "personalized_feed.admin.editorial.group"
                  }}</select.Option>
              </field.Control>
            </form.Field>
            <form.Field
              @name="group_id"
              @title={{i18n "personalized_feed.admin.editorial.group_id"}}
              as |field|
            ><field.Input @type="number" /></form.Field>
            <form.Field
              @name="weight"
              @title={{i18n "personalized_feed.admin.editorial.weight"}}
              @validation="required|number|min:0|max:100"
              as |field|
            ><field.Input @type="number" /></form.Field>
            <form.Actions><form.Submit
                @label="personalized_feed.admin.editorial.add"
              /></form.Actions>
          </div>
        </Form>
        <div class="personalized-feed-admin__cards">
          {{#each this.data.editorial_sources as |source|}}
            <article class="personalized-feed-admin__card">
              {{#if (eq this.editingEditorialSourceId source.id)}}
                <Form
                  @data={{this.editEditorialSourceData}}
                  @onSubmit={{this.saveEditorialSource}}
                  as |form|
                >
                  <form.Field
                    @name="name"
                    @title={{i18n "personalized_feed.admin.name"}}
                    @type="input"
                    @validation="required"
                    as |field|
                  ><field.Control /></form.Field>
                  <form.Field
                    @name="weight"
                    @title={{i18n "personalized_feed.admin.editorial.weight"}}
                    @validation="required|number|min:0|max:100"
                    as |field|
                  ><field.Input @type="number" /></form.Field>
                  <form.Actions><form.Submit /><DButton
                      @label="personalized_feed.admin.cancel"
                      @action={{this.cancelEditEditorialSource}}
                    /></form.Actions>
                </Form>
              {{else}}
                <h3>{{source.name}}</h3>
                <p>{{source.kind}}
                  ·
                  {{source.weight}}% ·
                  {{source.candidate_count}}
                  {{i18n "personalized_feed.admin.candidates"}}</p>
                <div class="personalized-feed-admin__actions">
                  <DButton
                    @icon="pencil"
                    @title="personalized_feed.admin.editorial.edit"
                    @action={{fn this.beginEditEditorialSource source}}
                  />
                  <DButton
                    @translatedLabel={{if
                      source.enabled
                      (i18n "personalized_feed.admin.editorial.disable")
                      (i18n "personalized_feed.admin.editorial.enable")
                    }}
                    @action={{fn this.toggleEditorialSource source}}
                  />
                  <DButton
                    @icon="trash-can"
                    @title="personalized_feed.admin.editorial.delete"
                    @action={{fn this.deleteEditorialSource source}}
                    class="btn-danger"
                  />
                </div>
              {{/if}}
            </article>
          {{/each}}
        </div>
      </section>
    </div>
  </template>
}
