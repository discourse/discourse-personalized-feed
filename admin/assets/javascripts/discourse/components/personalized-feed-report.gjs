import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { action } from "@ember/object";
import DSegmentedControl from "discourse/components/d-segmented-control";
import { eq } from "discourse/truth-helpers";
import {
  count,
  duration,
  label,
  percent,
  ratio,
} from "../lib/personalized-feed-format";

const SummaryTable = <template>
  <section class="personalized-feed-admin__table">
    <div class="personalized-feed-admin__controls">
      <h3>{{label @section}}</h3>
      {{yield}}
    </div>
    <p>{{@description}}</p>
    <table class="d-table" aria-label={{label @section}}>
      <thead class="d-table__header">
        <tr class="d-table__row">
          <th class="d-table__header-cell" scope="col">{{label @heading}}</th>
          {{#each @columns as |column|}}
            <th class="d-table__header-cell" scope="col">{{label column}}</th>
          {{/each}}
        </tr>
      </thead>
      <tbody class="d-table__body">
        {{#each @rows key="key" as |row|}}
          <tr class="d-table__row" data-metric={{row.key}}>
            <th class="d-table__cell --overview" scope="row">{{label
                row.key
              }}</th>
            {{#each row.cells as |cell|}}
              <td class="d-table__cell --detail">
                <div class="d-table__mobile-label">{{label cell.key}}</div>
                {{cell.value}}
              </td>
            {{/each}}
          </tr>
        {{/each}}
      </tbody>
    </table>
  </section>
</template>;

const Breakdown = <template>
  <section class="personalized-feed-admin__group" data-group={{@group.key}}>
    <h3>{{label @group.key}}</h3>
    <dl>
      {{#each @group.rows key="key" as |row|}}
        <div class="personalized-feed-admin__metric" data-metric={{row.key}}>
          <dt>{{label row.key}}</dt>
          <dd>
            {{row.value}}
            {{#if row.share}}
              <span class="personalized-feed-admin__share">{{row.share}}</span>
            {{/if}}
          </dd>
          {{#if @group.total}}
            <meter
              aria-label={{label row.key}}
              value={{row.amount}}
              min="0"
              max={{@group.total}}
            ></meter>
          {{/if}}
        </div>
      {{/each}}
    </dl>
    <p>{{@group.note}}</p>
  </section>
</template>;

const SOURCES = ["personalized", "fresh", "followed", "popular"];
const READ_STAGES = ["served", "exposed", "opened", "reads"];
const POSITIONS = ["positions_1_5", "positions_6_10", "positions_11_plus"];
const EVIDENCE = [
  "combined_topics",
  "semantic_topics",
  "collaborative_topics",
  "participants_topics",
  "tag_topics",
  "category_topics",
];
const FIRST_PAGE_GROUPS = {
  position: POSITIONS,
  support: EVIDENCE,
  replies: ["active_topics", "quiet_topics", "unmeasured_topics"],
};
const TIMINGS = ["build", "queue", "prepare", "wait"];
const BOUNDS = ["samples", "p50", "p95"];

export default class PersonalizedFeedReport extends Component {
  @tracked grouping = "position";
  groupings = Object.keys(FIRST_PAGE_GROUPS).map((value) => ({
    value,
    label: label(value),
  }));

  @action
  changeGrouping(grouping) {
    this.grouping = grouping;
  }

  get firstPageRows() {
    return this.readingRows(FIRST_PAGE_GROUPS[this.grouping]);
  }

  get firstPageDescription() {
    const model = this.args.model;
    if (this.grouping === "replies" && model.distinct_first_page_topics) {
      const slots = FIRST_PAGE_GROUPS.replies.reduce(
        (total, key) => total + (model[`${key}_served`] ?? 0),
        0
      );
      return label("replies_reach", {
        topics: count(model.distinct_first_page_topics),
        slots: count(slots),
        quiet: count(model.distinct_quiet_topics),
      });
    }
    return label(
      this.grouping === "position" ? "positions_note" : `${this.grouping}_note`
    );
  }

  get sources() {
    return this.readingRows(SOURCES);
  }

  get discoveries() {
    return this.readingRows(["recent_discovery", "other_discovery"]);
  }

  get discoverySummary() {
    const { other_discovery_reads: other, discovery_reads: total } =
      this.args.model;
    return label("discovery_note", { ratio: ratio(other ?? 0, total) });
  }

  readingRows(keys) {
    return keys.map((key) => ({
      key,
      cells: READ_STAGES.map((stage) => ({
        key: stage,
        value: count(this.args.model[`${key}_${stage}`]),
      })),
    }));
  }

  get timings() {
    return TIMINGS.map((key) => {
      const data = this.args.model.timings?.[key] || {};
      return {
        key,
        cells: BOUNDS.map((metric) => ({
          key: metric,
          value:
            metric === "samples"
              ? count(data.samples)
              : duration(data[`${metric}_ms`], data.max_bound_ms),
        })),
      };
    });
  }

  #group(
    key,
    names,
    { shares = false, note = {}, values = {}, suffix = "" } = {}
  ) {
    const rows = names.map((name) => {
      const amount = this.args.model[name + suffix] ?? 0;
      return { key: name, amount, value: values[name] ?? count(amount) };
    });
    const total = shares ? rows.reduce((sum, row) => sum + row.amount, 0) : 0;
    if (total) {
      rows.forEach((row) => (row.share = percent(row.amount, total)));
    }
    return { key, total, rows, note: label(`${key}_note`, note) };
  }

  get overview() {
    return [
      this.#group(
        "reach",
        [
          "eligible_users",
          "returning_users",
          "discovery_readers",
          "discovery_opens",
          "discovery_reads",
        ],
        {
          note: {
            audience: ratio(
              this.args.model.users,
              this.args.model.eligible_users
            ),
          },
        }
      ),
      this.#group(
        "feedback",
        [
          "feedback_more",
          "feedback_less",
          "feedback_dismiss",
          "feedback_exclude_seed",
        ],
        {
          note: {
            resets: count(this.args.model.feedback_automatic),
            restored: count(this.args.model.feedback_restore_seed),
            unhidden: count(this.args.model.feedback_undo),
          },
        }
      ),
    ];
  }

  get composition() {
    const model = this.args.model;
    return [
      this.#group(
        "leading",
        ["unseen_first_five", "continuing_first_five", "caught_up_first_five"],
        {
          shares: true,
          note: {
            breadth: model.ready_visits
              ? (
                  model.first_five_categories / model.ready_visits
                ).toLocaleString(undefined, { maximumFractionDigits: 1 })
              : label("no_sample"),
          },
        }
      ),
      this.#group(
        "placement",
        SOURCES.map((name) => `${name}_first_page`),
        { shares: true }
      ),
      this.#group("evidence", EVIDENCE, { shares: true, suffix: "_served" }),
      this.#group(
        "freshness",
        [
          "recent_first_page",
          "mid_age_first_page",
          "older_first_page",
          "archive_first_page",
        ],
        { shares: true }
      ),
    ];
  }

  get operations() {
    const model = this.args.model;
    return [
      this.#group(
        "readiness",
        [
          "ready_visits",
          "pending_visits",
          "no_history_visits",
          "no_matches_visits",
          "failed_visits",
        ],
        { shares: true }
      ),
      this.#group("pending", [
        "pending_ready",
        "pending_no_history",
        "pending_no_matches",
        "pending_failed",
      ]),
      this.#group("delivery", [
        "fill_only_visits",
        "empty_first_pages",
        "stale_visits",
        "fill_timeouts",
        "momentum_visits",
      ]),
      this.#group("preparations", [
        "demand_preparations",
        "warm_preparations",
        "partial_preparations",
        "failed_preparations",
      ]),
      this.#group(
        "coverage",
        [
          "matched_preparations",
          "collaborative_matched_seeds",
          "embedded_seeds",
          "semantic_matched_seeds",
        ],
        {
          values: {
            matched_preparations: ratio(
              model.matched_preparations,
              model.seeded_preparations
            ),
            collaborative_matched_seeds: ratio(
              model.collaborative_matched_seeds,
              model.seeds
            ),
            embedded_seeds: ratio(model.embedded_seeds, model.embedding_seeds),
            semantic_matched_seeds: ratio(
              model.semantic_matched_seeds,
              model.embedded_seeds
            ),
          },
        }
      ),
      this.#group("issues", [
        "capacity_retries",
        "capacity_failures",
        "collaborative_errors",
        "semantic_errors",
        "local_errors",
      ]),
    ];
  }

  get activity() {
    const data = this.args.model.topic_activity;
    if (data?.counts) {
      return label("activity", {
        recent: count(data.counts[30]),
        year: count(data.counts[365]),
        total: count(data.total),
        date: moment.unix(data.measured_at).utc().format("lll"),
      });
    }
    return label(data?.error ? "activity_timeout" : "activity_missing");
  }

  get momentum() {
    const data = this.args.model.momentum;
    if (!data?.measured_at) {
      return label("momentum_missing");
    }
    return label("momentum", {
      active: count(data.active),
      topics: count(data.topics),
      duration: count(data.duration_ms),
      date: moment.unix(data.measured_at).utc().format("lll"),
    });
  }

  get health() {
    const status = this.args.model.health;
    if (status?.last_error) {
      return label("retrieval_error", {
        type: status.last_error,
        date: moment.utc(status.failed_at).format("lll"),
      });
    }
    return status?.last_success
      ? label("last_success", {
          date: moment.utc(status.last_success).format("lll"),
        })
      : label("last_unknown");
  }

  <template>
    {{#if (eq @view "overview")}}
      <SummaryTable
        @columns={{READ_STAGES}}
        @description={{label "reading_description"}}
        @heading="source"
        @rows={{this.sources}}
        @section="reading"
      />
      <div class="personalized-feed-admin__grid">
        {{#each this.overview as |group|}}
          <Breakdown @group={{group}} />
        {{/each}}
      </div>
      <SummaryTable
        @columns={{READ_STAGES}}
        @description={{this.discoverySummary}}
        @heading="activity_rank"
        @rows={{this.discoveries}}
        @section="discovery"
      />
    {{else if (eq @view "composition")}}
      <div class="personalized-feed-admin__grid">
        {{#each this.composition as |group|}}
          <Breakdown @group={{group}} />
        {{/each}}
      </div>
      <SummaryTable
        @columns={{READ_STAGES}}
        @description={{this.firstPageDescription}}
        @heading={{this.grouping}}
        @rows={{this.firstPageRows}}
        @section="first_page_reading"
      >
        <DSegmentedControl
          class="personalized-feed-admin__grouping"
          @items={{this.groupings}}
          @label="personalized_feed.admin.group_by"
          @name="personalized-feed-reading-group"
          @onSelect={{this.changeGrouping}}
          @size="small"
          @value={{this.grouping}}
        />
      </SummaryTable>
    {{else}}
      <section class="personalized-feed-admin__health">
        <h3>{{label "health" version=@model.ranking_version}}</h3>
        <p>{{this.health}}</p>
        <p>{{if
            @model.embeddings_available
            (label "embeddings_available")
            (label "embeddings_unavailable")
          }}</p>
        <p>{{this.activity}}</p>
        <p>{{this.momentum}}</p>
        {{#if @model.momentum.sparse}}
          <p>{{label
              "momentum_sparse"
              minimum=@model.momentum.minimum_active
            }}</p>
        {{/if}}
        {{#if @model.momentum.timed_out}}
          <p class="alert alert-warning">{{label "momentum_timeout"}}</p>
        {{/if}}
        {{#if @model.momentum.errors.length}}
          <p class="alert alert-warning">{{label "momentum_partial"}}</p>
        {{/if}}
      </section>
      <SummaryTable
        @columns={{BOUNDS}}
        @description={{label "timing_description"}}
        @heading="stage"
        @rows={{this.timings}}
        @section="timing"
      />
      <div class="personalized-feed-admin__grid">
        {{#each this.operations as |group|}}
          <Breakdown @group={{group}} />
        {{/each}}
      </div>
    {{/if}}
  </template>
}
