# frozen_string_literal: true

[
  { name: "iPhone", slug: "iphone", kind: :semantic, query: "iPhone" },
  { name: "Staff", slug: "staff", kind: :staff, role_key: "staff" },
  { name: "Star", slug: "star", kind: :group, role_key: "star" },
].each do |attributes|
  PersonalizedFeed::Interest.seed(:slug) do |interest|
    interest.name = attributes[:name]
    interest.slug = attributes[:slug]
    interest.kind = attributes[:kind]
    interest.query = attributes[:query].to_s
    interest.role_key = attributes[:role_key].to_s
    interest.enabled = true
  end
end
