# frozen_string_literal: true

require "test_helper"

module JobIteration
  class ActiveRecordBatchEnumeratorTest < IterationUnitTest
    SQL_TIME_FORMAT = "%Y-%m-%d %H:%M:%S.%N"

    test "#each yields batches as relation with the last record's cursor position" do
      enum = build_enumerator
      product_batches = Product.order(:id).take(4).in_groups_of(2).map { |product| [product, product.last.id] }

      enum.first(2).each_with_index do |(batch, cursor), index|
        assert batch.is_a?(ActiveRecord::Relation)
        assert_equal product_batches[index].first, batch
        assert_equal product_batches[index].last, cursor
      end
    end

    test "#each yields relations repeatedly" do
      enum = build_enumerator(cursor: 2)
      assert_equal 4, enum.to_a.size
      assert_equal 4, enum.to_a.size
    end

    test "#each yields unloaded relations" do
      enum = build_enumerator
      relation, _ = enum.first

      refute_predicate relation, :loaded?
    end

    test "around_query wraps size and cursor queries but not yielded relation loads" do
      query_running = false
      observed_queries = []
      around_query = ->(&query) do
        query_running = true
        query.call
      ensure
        query_running = false
      end
      query_subscriber = ->(*, payload) do
        next unless payload[:sql].include?("FROM `products`")

        observed_queries << [payload[:name], query_running]
      end

      ActiveSupport::Notifications.subscribed(query_subscriber, "sql.active_record") do
        enum = build_enumerator(around_query: around_query)
        assert_equal(5, enum.size)
        relation, _ = enum.first
        relation.load
      end

      assert_equal(
        [
          ["Product Count", true],
          ["Product Pluck", true],
          ["Product Load", false],
        ],
        observed_queries,
      )
    end

    test "#each yields relations that preserve the existing conditions (like ActiveRecord::Batches)" do
      enum = build_enumerator(relation: Product.where("name LIKE 'lipstick%'"))
      relation, _ = enum.first
      assert_includes relation.to_sql, "lipstick"
    end

    test "#each yields enumerator when called without a block" do
      enum = build_enumerator.each
      assert enum.is_a?(Enumerator)
      assert_not_nil enum.size
    end

    test "#each doesn't yield anything if the relation is empty" do
      enum = build_enumerator(relation: Product.none)

      assert_equal([], enum.to_a)
    end

    test "#size returns size of the Enumerator" do
      enum = build_enumerator
      assert_equal 5, enum.size # 5 batches of 2
      enum = build_enumerator(batch_size: 3)
      assert_equal 4, enum.size # 3 batches of 3, 1 batch of 1
    end

    test "#size returns size of the Enumerator with a subset of columns" do
      enum = build_enumerator(relation: Product.select(:id, :name))
      assert_equal 5, enum.size # 5 batches of 2
      enum = build_enumerator(relation: Product.select(:id, :name), batch_size: 3)
      assert_equal 4, enum.size # 3 batches of 3, 1 batch of 1
    end

    test "batch size is configurable" do
      enum = build_enumerator(batch_size: 4)
      products = Product.order(:id).take(4)

      assert_equal([products, products.last.id], enum.first)
    end

    test "columns are configurable" do
      enum = build_enumerator(columns: [:updated_at])
      products = Product.order(:updated_at).take(2)

      expected_product_cursor = products.last.updated_at.utc.strftime(SQL_TIME_FORMAT)
      assert_equal([products, expected_product_cursor], enum.first)
    end

    test "columns can be an array" do
      enum = build_enumerator(columns: [:updated_at, :id])
      products = Product.order(:updated_at, :id).take(2)

      expected_product_cursor = [products.last.updated_at.utc.strftime(SQL_TIME_FORMAT), products.last.id]
      assert_equal([products, expected_product_cursor], enum.first)
    end

    test "columns configured with primary key only queries primary key column once" do
      queries = track_queries do
        enum = build_enumerator(columns: [:updated_at, :id])
        enum.first
      end
      assert_match(/\A\s?`products`.`updated_at`, `products`.`id`\z/, queries.first[/SELECT (.*) FROM/, 1])
    end

    test "columns use UTC during serialization if they are Time" do
      enum = build_enumerator(columns: [:updated_at])
      products = Product.order(:updated_at).take(2)

      expected_product_cursor = products.last.updated_at.utc.strftime(SQL_TIME_FORMAT)
      assert_equal([products, expected_product_cursor], enum.first)
    end

    test "cursor can be used to resume" do
      products = Product.order(:id).take(3)

      enum = build_enumerator(cursor: products.shift.id)

      assert_equal([products, products.last.id], enum.first)
    end

    test "using custom timezone results in a cursor with the correct offset" do
      custom_timezone = "Eastern Time (US & Canada)"
      enum = build_enumerator(columns: [:created_at, :id], timezone: custom_timezone)
      shops = Product.order(:created_at, :id).take(2)

      cursor = [shops.last.created_at.in_time_zone(custom_timezone).strftime(SQL_TIME_FORMAT), shops.last.id]
      assert_equal([shops, cursor], enum.first)
    end

    test "columns with date type are serialized to ISO8601 format" do
      Event.create!(name: "Conference", occurred_on: Date.new(2025, 10, 15))
      Event.create!(name: "Workshop", occurred_on: Date.new(2025, 10, 20))

      enum = build_enumerator(relation: Event.all, columns: [:occurred_on])
      events = Event.order(:occurred_on).take(2)

      assert_equal([events, "2025-10-20"], enum.first)
    end

    test "cursor can be used to resume on date column" do
      Event.create!(name: "Event 1", occurred_on: Date.new(2025, 1, 10))
      Event.create!(name: "Event 2", occurred_on: Date.new(2025, 1, 20))
      Event.create!(name: "Event 3", occurred_on: Date.new(2025, 1, 30))

      enum = build_enumerator(relation: Event.all, columns: [:occurred_on, :id], cursor: ["2025-01-10", Event.first.id])
      events = Event.order(:occurred_on, :id).offset(1).take(2)

      cursor = [events.last.occurred_on.iso8601, events.last.id]
      assert_equal([events, cursor], enum.first)
    end

    test "cursor can be used to resume on multiple columns" do
      enum = build_enumerator(columns: [:created_at, :id])
      products = Product.order(:created_at, :id).take(2)

      cursor = [products.last.created_at.utc.strftime(SQL_TIME_FORMAT), products.last.id]
      assert_equal([products, cursor], enum.first)

      enum = build_enumerator(columns: [:created_at, :id], cursor: cursor)
      products = Product.order(:created_at, :id).offset(2).take(2)

      cursor = [products.last.created_at.utc.strftime(SQL_TIME_FORMAT), products.last.id]
      assert_equal([products, cursor], enum.first)
    end

    test "one query performed per batch, plus an additional one for the empty cursor" do
      enum = build_enumerator
      num_batches = 0
      queries = track_queries do
        enum.each { num_batches += 1 }
      end

      expected_num_queries = num_batches + 1
      assert_equal expected_num_queries, queries.size
    end

    test "enumerator will raise ConditionNotSupportedError if the relation is ordered" do
      assert_raise(JobIteration::ActiveRecordCursor::ConditionNotSupportedError) do
        build_enumerator(relation: Product.order(created_at: :desc))
      end
    end

    test "(composite primary key) #each yields batches as relation with the last record's cursor position" do
      seed_orders!

      enum = build_enumerator(relation: Order.all)
      order_batches = Order.order(:id).take(4).in_groups_of(2).map { |order| [order, order.last.id] }

      enum.first(2).each_with_index do |(batch, cursor), index|
        assert batch.is_a?(ActiveRecord::Relation)
        assert_equal order_batches[index].first, batch
        assert_equal order_batches[index].last, cursor
      end
    end

    test "(composite primary key) columns without a primary key column yields cursors without the unspecified value" do
      seed_orders!

      enum = build_enumerator(relation: Order.all, columns: [:name, :shop_id])
      orders = Order.order(:name, :shop_id).take(2)

      cursor = [orders.last.name, orders.last.shop_id]
      assert_equal([orders, cursor], enum.first)
    end

    test "(composite primary key) cursor can be used to resume on multiple columns" do
      seed_orders!

      enum = build_enumerator(relation: Order.all, columns: [:name, :id])
      orders = Order.order(:name, :id).take(2)

      cursor = [orders.last.name, orders.last.id_value]
      assert_equal([orders, cursor], enum.first)

      enum = build_enumerator(relation: Order.all, columns: [:name, :id], cursor: cursor)
      orders = Order.order(:name, :id).offset(2).take(2)

      cursor = [orders.last.name, orders.last.id_value]
      assert_equal([orders, cursor], enum.first)
    end

    test "(composite primary key) columns missing primary key column still queries for primary key values" do
      queries = track_queries do
        enum = build_enumerator(relation: Order.all, columns: [:name])
        enum.first
      end
      assert_match(/\A\s?`orders`.`name`, `orders`.`shop_id`, `orders`.`id`\z/, queries.first[/SELECT (.*) FROM/, 1])
    end

    test "(composite primary key) columns with only one primary key column still queries for all primary key values" do
      queries = track_queries do
        enum = build_enumerator(relation: Order.all, columns: [Order.arel_table[:id], :name])
        enum.first
      end
      assert_match(/\A\s?`orders`.`id`, `orders`.`name`, `orders`.`shop_id`\z/, queries.first[/SELECT (.*) FROM/, 1])
    end

    test "(composite primary key) columns configured with primary key only queries primary key columns once" do
      queries = track_queries do
        enum = build_enumerator(relation: Order.all, columns: [:name, :id, Order.arel_table[:shop_id]])
        enum.first
      end
      assert_match(/\A\s?`orders`.`name`, `orders`.`id`, `orders`.`shop_id`\z/, queries.first[/SELECT (.*) FROM/, 1])
    end

    test "(composite primary key) one query performed per batch, plus an additional one for the empty cursor" do
      seed_orders!

      enum = build_enumerator(relation: Order.all)
      num_batches = 0
      queries = track_queries do
        enum.each { num_batches += 1 }
      end

      expected_num_queries = num_batches + 1
      assert_equal expected_num_queries, queries.size
    end

    test "emits unquoted integer cursor predicates for primary key columns" do
      first_id = Product.order(:id).first.id
      queries = track_queries do
        build_enumerator(batch_size: 1).take(2)
      end

      assert(queries.any? { |sql| sql.match?(/`products`\.`id` > #{first_id}\b/) })
    end

    test "Arel attributes and deprecated joined column strings yield the same batch cursors" do
      scope = Product.joins(:comments)
      expected = Comment.order(:id).pluck(:id, :product_id).each_slice(2).map(&:last)
      columns = [Comment.arel_table[:id], Product.arel_table[:id]]

      assert_not_deprecated(JobIteration::Deprecation) do
        batches = build_enumerator(relation: scope, columns: columns, batch_size: 2).take(expected.size + 1)
        assert_equal(expected, batches.map(&:last))
      end

      batches, warnings = collect_deprecations(JobIteration::Deprecation) do
        enum = build_enumerator(relation: scope, columns: ["comments.id", "products.id"], batch_size: 2)
        enum.take(expected.size + 1)
      end
      assert_equal(expected, batches.map(&:last))
      assert_equal(1, warnings.size)
      assert_includes(warnings.first, "Table-qualified cursor column strings are deprecated")
    end

    test "a joined ID does not replace the base primary key when plucking batches" do
      scope = Product.joins(:comments)
      enum = build_enumerator(relation: scope, columns: [Comment.arel_table[:id]], batch_size: 1)
      comment = Comment.order(:id).last
      batch, cursor = enum.take(Comment.count).last
      assert_equal(comment.id, cursor)
      assert_equal([comment.product_id], batch.pluck("products.id").uniq)
    end

    test "serializes custom Active Record attribute types while keeping Ruby cursors" do
      [1, 2, 3].each { |id| EncodedRecord.create!(id: id, name: "record-#{id}") }

      batches = nil
      queries = track_queries do
        # Bound the walk in case a regression keeps returning the first batch.
        enum = build_enumerator(relation: EncodedRecord.all, batch_size: 1)
        batches = enum.take(4).map { |batch, cursor| [batch.pluck(:id), cursor] }
      end

      assert_equal([[[1], 1], [[2], 2], [[3], 3]], batches)
      batches.each { |_ids, cursor| assert_instance_of(Integer, cursor) }
      assert(queries.any? { |sql| sql.include?("`encoded_records`.`id` > 'id:0000000001'") })

      [1, "1"].each do |position|
        enum = build_enumerator(relation: EncodedRecord.all, batch_size: 2, cursor: position)
        resumed = enum.take(2).map { |batch, cursor| [batch.pluck(:id), cursor] }
        assert_equal([[[2, 3], 3]], resumed)
      end
    end

    test "preserves the timestamp string when resuming from a datetime cursor" do
      timestamp = "2026-11-01 01:30:00.123456789"
      queries = track_queries do
        build_enumerator(columns: [:created_at, :id], cursor: [timestamp, 1]).first
      end

      assert_includes(queries.first, "`products`.`created_at` > '#{timestamp}'")
    end

    test "handles out-of-range integer cursors without raising RangeError" do
      assert_equal([], build_enumerator(cursor: 2**63).to_a)
      assert_equal(
        Product.order(:id).pluck(:id),
        build_enumerator(cursor: -(2**64)).flat_map { |batch, _cursor| batch.pluck(:id) },
      )
    end

    private

    def build_enumerator(
      relation: Product.all,
      batch_size: 2,
      timezone: nil,
      columns: nil,
      cursor: nil,
      around_query: nil
    )
      options = {
        batch_size: batch_size,
        timezone: timezone,
        columns: columns,
        cursor: cursor,
      }
      options[:around_query] = around_query if around_query

      JobIteration::ActiveRecordBatchEnumerator.new(relation, **options)
    end

    def seed_orders!
      Order.create!(shop_id: 1, name: "T-shirt")
      Order.create!(shop_id: 1, name: "Jeans")
      Order.create!(shop_id: 2, name: "Ballcap")
      Order.create!(shop_id: 3, name: "Jacket")
    end
  end
end
