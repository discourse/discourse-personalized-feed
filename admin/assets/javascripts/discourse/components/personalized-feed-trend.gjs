import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { fn } from "@ember/helper";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import { modifier } from "ember-modifier";
import { number } from "discourse/lib/formatter";
import { eq } from "discourse/truth-helpers";
import DButton from "discourse/ui-kit/d-button";
import { count, label, ratio } from "../lib/personalized-feed-format";

export default class PersonalizedFeedTrend extends Component {
  @tracked selectedDate;

  // Keep the most recent days in view on narrow displays without scrolling the page.
  revealSelection = modifier((element, [date]) => {
    const bar = element.querySelector(`[data-day="${date}"]`);
    if (bar) {
      const frame = element.getBoundingClientRect();
      const bounds = bar.getBoundingClientRect();
      element.scrollLeft +=
        Math.min(0, bounds.left - frame.left) +
        Math.max(0, bounds.right - frame.right);
    }
  });

  get selected() {
    return (
      this.args.days.find((day) => day.day === this.selectedDate) ??
      this.args.days.at(-1)
    );
  }

  get details() {
    const day = this.selected;
    return label("day_summary", {
      ready: ratio(day.ready_visits, day.visits),
      reads: count(day.discovery_reads),
      empty: count(day.empty_first_pages),
    });
  }

  get bars() {
    const days = this.args.days;
    const maximum = Math.max(1, ...days.map((row) => row.visits));
    return days.map((day) => {
      const date = moment.utc(day.day);
      const height = (100 * day.visits) / maximum;
      const ready = (100 * day.ready_visits) / maximum;
      return {
        date: day.day,
        total: days.length === 7 ? number(day.visits) : null,
        day: date.format("D"),
        description: label("day_label", {
          date: date.format("ll"),
          visits: count(day.visits),
          ready: count(day.ready_visits),
          reads: count(day.discovery_reads),
        }),
        height,
        y: 100 - height,
        ready,
        readyY: 100 - ready,
      };
    });
  }

  get dateLabel() {
    return moment.utc(this.selected.day).format("ll");
  }

  @action
  selectDate(date) {
    this.selectedDate = date;
  }

  <template>
    <section
      class="personalized-feed-trend"
      aria-label={{label "daily_visits"}}
    >
      <div class="personalized-feed-trend__top">
        <h3>{{label "daily_visits"}}</h3>
        <div class="personalized-feed-trend__legend">
          <span class="--ready">{{label "ready"}}</span>
          <span>{{label "other_visits"}}</span>
        </div>
      </div>
      <div
        class="personalized-feed-trend__scroll"
        {{this.revealSelection this.selected.day}}
      >
        <div class="personalized-feed-trend__bars">
          {{#each this.bars key="date" as |bar|}}
            <DButton
              class="btn-flat personalized-feed-trend__bar"
              data-day={{bar.date}}
              @action={{fn this.selectDate bar.date}}
              @ariaPressed={{eq this.selected.day bar.date}}
              @translatedAriaLabel={{bar.description}}
              @translatedTitle={{bar.description}}
              {{on "focus" (fn this.selectDate bar.date)}}
            >
              {{#if bar.total}}
                <span
                  class="personalized-feed-trend__total"
                >{{bar.total}}</span>
              {{/if}}
              <svg
                aria-hidden="true"
                preserveAspectRatio="none"
                viewBox="0 0 10 100"
              >
                <rect width="10" height={{bar.height}} y={{bar.y}}></rect>
                <rect
                  class="--ready"
                  width="10"
                  height={{bar.ready}}
                  y={{bar.readyY}}
                ></rect>
              </svg>
              <span>{{bar.day}}</span>
            </DButton>
          {{/each}}
        </div>
      </div>
      <div class="personalized-feed-trend__details" aria-live="polite">
        <time datetime={{this.selected.day}}>{{this.dateLabel}}</time>
        {{this.details}}
      </div>
    </section>
  </template>
}
