import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { action } from "@ember/object";
import { service } from "@ember/service";
import DSegmentedControl from "discourse/components/d-segmented-control";
import { ajax } from "discourse/lib/ajax";
import { eq } from "discourse/truth-helpers";
import DEmptyState from "discourse/ui-kit/d-empty-state";
import DPageSubheader from "discourse/ui-kit/d-page-subheader";
import DStatTiles from "discourse/ui-kit/d-stat-tiles";
import { count, label, percent, ratio } from "../lib/personalized-feed-format";
import PersonalizedFeedReport from "./personalized-feed-report";
import PersonalizedFeedTrend from "./personalized-feed-trend";

export default class PersonalizedFeedAdmin extends Component {
  @service a11y;

  @tracked view = "overview";
  @tracked result;
  @tracked requestedPeriod;
  @tracked error;
  @tracked loading = false;

  views = ["overview", "composition", "operations"].map((value) => ({
    value,
    label: label(value),
  }));

  periods = [7, 28].map((days) => ({
    value: String(days),
    label: label("days", { count: days }),
  }));

  get report() {
    return this.result ?? this.args.model;
  }

  get period() {
    return this.requestedPeriod ?? String(this.report.days);
  }

  get range() {
    const data = this.report.daily;
    if (!data?.length) {
      return label("description");
    }
    return label("range", {
      start: moment.utc(data[0].day).format("ll"),
      end: moment.utc(data.at(-1).day).format("ll"),
    });
  }

  get tiles() {
    const data = this.report;
    return [
      { key: "visits", value: data.visits },
      { key: "users", value: data.users },
      {
        key: "ready",
        // Earlier DStatTiles displays the count and ignores formattedValue.
        value: data.ready_visits,
        formattedValue: percent(data.ready_visits, data.visits),
        ratio: ratio(data.ready_visits, data.visits),
      },
      { key: "discovery_reads", value: data.discovery_reads },
    ].map((tile) => ({
      ...tile,
      formattedValue: tile.formattedValue ?? count(tile.value),
      label: label(tile.key),
      tooltip: label(`${tile.key}_help`, {
        ratio: tile.ratio,
        rate: tile.formattedValue,
      }),
    }));
  }

  @action
  switchView(view) {
    this.view = view;
  }

  @action
  async switchPeriod(days) {
    if (this.loading) {
      return;
    }
    this.loading = true;
    this.requestedPeriod = days;
    this.error = null;
    try {
      this.result = await ajax("/admin/personalized-feed.json", {
        data: { days },
      });
      this.a11y.announce(this.range, "polite");
    } catch {
      this.error = label("load_error");
    } finally {
      this.requestedPeriod = null;
      this.loading = false;
    }
  }

  <template>
    <section
      class="personalized-feed-admin"
      aria-busy={{if this.loading "true" "false"}}
    >
      <DPageSubheader
        @titleLabel={{label "insights"}}
        @descriptionLabel={{this.range}}
      />
      <div class="personalized-feed-admin__controls">
        <DSegmentedControl
          class="personalized-feed-admin__views"
          @items={{this.views}}
          @label="personalized_feed.admin.view"
          @name="personalized-feed-report"
          @onSelect={{this.switchView}}
          @size="small"
          @value={{this.view}}
        />
        <DSegmentedControl
          class="personalized-feed-admin__periods"
          @items={{this.periods}}
          @label="personalized_feed.admin.period"
          @name="personalized-feed-period"
          @onSelect={{this.switchPeriod}}
          @size="small"
          @value={{this.period}}
          disabled={{this.loading}}
        />
      </div>
      {{#if this.error}}
        <p class="alert alert-error" role="alert">{{this.error}}</p>
      {{/if}}
      {{#if this.report.health.last_error}}
        <p class="alert alert-warning">{{label "recent_failure"}}</p>
      {{/if}}
      {{#if this.report.visits}}
        <DStatTiles as |tiles|>
          {{#each this.tiles key="key" as |tile|}}
            <tiles.Tile
              @label={{tile.label}}
              @value={{tile.value}}
              @formattedValue={{tile.formattedValue}}
              @tooltip={{tile.tooltip}}
            />
          {{/each}}
        </DStatTiles>
        {{#if (eq this.view "overview")}}
          {{#if this.report.daily.length}}
            <PersonalizedFeedTrend @days={{this.report.daily}} />
          {{/if}}
        {{/if}}
        <PersonalizedFeedReport @model={{this.report}} @view={{this.view}} />
      {{else if (eq this.view "operations")}}
        <PersonalizedFeedReport @model={{this.report}} @view={{this.view}} />
      {{else}}
        <DEmptyState
          @title={{label "empty_title"}}
          @body={{label
            "empty_body"
            eligible=(count this.report.eligible_users)
          }}
        />
      {{/if}}
      <p class="personalized-feed-admin__retention">{{label "retention"}}</p>
    </section>
  </template>
}
