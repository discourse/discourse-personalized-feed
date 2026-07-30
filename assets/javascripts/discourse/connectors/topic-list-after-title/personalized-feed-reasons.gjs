import { eq } from "discourse/truth-helpers";
import dIcon from "discourse/ui-kit/helpers/d-icon";
import { i18n } from "discourse-i18n";

const PersonalizedFeedReasons = <template>
  {{#if @outletArgs.topic.personalized_reasons}}
    <span
      class="personalized-feed-reasons"
      aria-label={{i18n "personalized_feed.why_recommended"}}
    >
      {{#each @outletArgs.topic.personalized_reasons as |reason|}}
        <span class="personalized-feed-reasons__reason">
          {{#if (eq reason.kind "hot")}}
            {{dIcon "fire"}}
            <span>{{i18n "personalized_feed.reasons.hot"}}</span>
          {{else if (eq reason.kind "editorial")}}
            {{dIcon "bullhorn"}}
            <span>
              {{i18n
                "personalized_feed.reasons.editorial"
                name=reason.interest_name
              }}
            </span>
          {{else}}
            {{dIcon "wand-magic-sparkles"}}
            <span>
              {{i18n
                "personalized_feed.reasons.interest"
                name=reason.interest_name
              }}
            </span>
          {{/if}}
        </span>
      {{/each}}
    </span>
  {{/if}}
</template>;

export default PersonalizedFeedReasons;
