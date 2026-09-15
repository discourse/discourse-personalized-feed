import { i18n } from "discourse-i18n";

export default <template>
  <section class="personalized-feed-admin">
    <h2>{{i18n "personalized_feed.admin.title"}}</h2>
    <p>{{i18n "personalized_feed.admin.description"}}</p>
    {{#unless @model.embeddings_available}}<p class="alert alert-warning">{{i18n
          "personalized_feed.fallback"
        }}</p>{{/unless}}
    {{#if @model.health.last_error}}<p class="alert alert-warning">{{i18n
          "personalized_feed.admin.retrieval_error"
        }}
        {{@model.health.last_error}}</p>{{/if}}
    <dl>
      <dt>{{i18n "personalized_feed.admin.sessions"}}</dt><dd
      >{{@model.sessions}}</dd>
      <dt>{{i18n "personalized_feed.admin.served"}}</dt><dd
      >{{@model.served}}</dd>
      <dt>{{i18n "personalized_feed.admin.exposed"}}</dt><dd
      >{{@model.exposed}}</dd>
      <dt>{{i18n "personalized_feed.admin.opened"}}</dt><dd
      >{{@model.opened}}</dd>
      <dt>{{i18n "personalized_feed.admin.users"}}</dt><dd>{{@model.users}}</dd>
    </dl>
  </section>
</template>
