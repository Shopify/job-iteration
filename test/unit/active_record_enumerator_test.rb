# frozen_string_literal: true

require "test_helper"

module JobIteration
  class ActiveRecordEnumeratorTest < IterationUnitTest
    SQL_TIME_FORMAT = "%Y-%m-%d %H:%M:%S.%N"
    test "#records yields every record with their cursor position" do
      enum = build_enumerator.records
      shop_id_tuples = Product.all.order(:id).take(3).map { |shop| [shop, shop.id] }
      assert_equal Product.all.count, enum.size
      enum.first(3).each_with_index do |shop_id, index|
        assert_equal shop_id_tuples[index], shop_id
      end
    end

    test "replaying records starts at the original cursor without repeating the deprecation" do
      _, warnings = collect_deprecations(JobIteration::Deprecation) do
        enum = build_enumerator(columns: ["products.id"], cursor: Product.first.id).records
        first_pass = enum.to_a
        assert_equal(9, first_pass.size)
        assert_equal(first_pass, enum.to_a)
      end
      assert_equal(1, warnings.size)
    end

    test "#records doesn't yield anything if the relation is empty" do
      enum = build_enumerator(relation: Product.none).records

      assert_equal([], enum.to_a)
      assert_equal 0, enum.size
    end

    test "#batches yeilds batches of records with the last record's cursor position" do
      enum = build_enumerator.batches
      shop_id_tuples =
        Product.order(:id).take(4).in_groups_of(2).map { |shops| [shops, shops.last.id] }

      enum.first(2).each_with_index do |shop_id, index|
        assert_equal shop_id_tuples[index], shop_id
      end
    end

    test "#batches doesn't yield anything if the relation is empty" do
      enum = build_enumerator(relation: Product.none).batches

      assert_equal([], enum.to_a)
    end

    test "#batches continues iterating until ActiveRecordCursor returns nil" do
      shops = [Product.first, Product.last]
      JobIteration::ActiveRecordCursor
        .any_instance
        .stubs(:next_batch)
        .returns([shops[0]], [], [shops[1]], nil)

      enum = build_enumerator.batches
      enum.each_with_index do |batch, index|
        assert_equal [[shops[index]], shops[index].id], batch
      end
    end

    test "batch size is configurable" do
      enum = build_enumerator(batch_size: 4).batches
      shops = Product.order(:id).take(4)

      assert_equal([shops, shops.last.id], enum.first)
    end

    class StubbedCursor
      include ActiveSupport::Testing::TimeHelpers
      def initialize(wait_time:)
        @wait_time = wait_time
      end

      def next_batch(*)
        travel(@wait_time)
      end
    end

    test "enumerator next batch is instrumented with proper duration" do
      wait_time = 15.seconds
      freeze_time do
        stubbed_cursor = StubbedCursor.new(wait_time: wait_time)

        ActiveSupport::Notifications.subscribe("active_record_cursor.iteration") do |*args|
          ActiveSupport::Notifications.unsubscribe("active_record_cursor.iteration")
          event = ActiveSupport::Notifications::Event.new(*args)
          assert_equal(wait_time.in_milliseconds, event.duration)
        end
        enum = build_enumerator
        enum.send(:instrument_next_batch, stubbed_cursor)
      end
    end

    test "enumerator next batch is instrumented" do
      ActiveSupport::Notifications.expects(:instrument).with("active_record_cursor.iteration")
      enum = build_enumerator.batches
      enum.first
    end

    test "columns are configurable" do
      enum = build_enumerator(columns: [:updated_at]).batches
      shops = Product.order(:updated_at).take(2)

      assert_equal([shops, shops.last.updated_at.utc.strftime(SQL_TIME_FORMAT)], enum.first)
    end

    test "columns can be an array" do
      enum = build_enumerator(columns: [:updated_at, :id]).batches
      shops = Product.order(:updated_at, :id).take(2)

      assert_equal([shops, [shops.last.updated_at.utc.strftime(SQL_TIME_FORMAT), shops.last.id]], enum.first)
    end

    test "cursor can be used to resume" do
      shops = Product.order(:id).take(3)

      enum = build_enumerator(cursor: shops.shift.id).batches

      assert_equal([shops, shops.last.id], enum.first)
    end

    test "cursor can be used to resume on multiple columns" do
      enum = build_enumerator(columns: [:created_at, :id]).batches
      shops = Product.order(:created_at, :id).take(2)

      cursor = [shops.last.created_at.utc.strftime(SQL_TIME_FORMAT), shops.last.id]
      assert_equal([shops, cursor], enum.first)

      enum = build_enumerator(columns: [:created_at, :id], cursor: cursor).batches
      shops = Product.order(:created_at, :id).offset(2).take(2)

      cursor = [shops.last.created_at.utc.strftime(SQL_TIME_FORMAT), shops.last.id]
      assert_equal([shops, cursor], enum.first)
    end

    test "using custom timezone results in a cursor with the correct offset" do
      custom_timezone = "Eastern Time (US & Canada)"
      enum = build_enumerator(columns: [:created_at, :id], timezone: custom_timezone).batches
      shops = Product.order(:created_at, :id).take(2)

      cursor = [shops.last.created_at.in_time_zone(custom_timezone).strftime(SQL_TIME_FORMAT), shops.last.id]
      assert_equal([shops, cursor], enum.first)
    end

    test "columns with date type are serialized to ISO8601 format" do
      Event.create!(name: "Conference", occurred_on: Date.new(2025, 10, 15))
      Event.create!(name: "Workshop", occurred_on: Date.new(2025, 10, 20))

      enum = build_enumerator(relation: Event.all, columns: [:occurred_on]).batches
      events = Event.order(:occurred_on).take(2)

      assert_equal([events, "2025-10-20"], enum.first)
    end

    test "cursor can be used to resume on date column" do
      Event.create!(name: "Event 1", occurred_on: Date.new(2025, 1, 10))
      Event.create!(name: "Event 2", occurred_on: Date.new(2025, 1, 20))
      Event.create!(name: "Event 3", occurred_on: Date.new(2025, 1, 30))

      enum = build_enumerator(relation: Event.all, columns: [:occurred_on, :id], cursor: ["2025-01-10", Event.first.id]).batches
      events = Event.order(:occurred_on, :id).offset(1).take(2)

      cursor = [events.last.occurred_on.iso8601, events.last.id]
      assert_equal([events, cursor], enum.first)
    end

    test "around_query wraps size and page queries but not record processing" do
      query_running = false
      observed_queries = []
      processed_states = []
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
        enum = build_enumerator(around_query: around_query).records
        assert_equal(10, enum.size)
        enum.each { processed_states << query_running }
      end

      assert_equal([["Product Count", true]], observed_queries.first(1))
      assert_equal([["Product Load", true]], observed_queries.drop(1).uniq)
      assert_equal([false], processed_states.uniq)
    end

    test "#size returns the number of items in the relation" do
      enum = build_enumerator(relation: Product.all)

      assert_equal(10, enum.size)
    end

    test "#size returns the number of items in a relation with a subset of columns" do
      enum = build_enumerator(relation: Product.select(:id, :name), columns: [:id, :name])

      assert_equal(10, enum.size)
    end

    test "enumerator for a relation with a composite primary key" do
      TravelRoute.create!(origin: "A", destination: "B")
      TravelRoute.create!(origin: "A", destination: "C")
      TravelRoute.create!(origin: "B", destination: "A")

      enum = build_enumerator(relation: TravelRoute.all, batch_size: 2)

      cursors = []
      enum.records.each { |_record, cursor| cursors << cursor }

      assert_equal([["A", "B"], ["A", "C"], ["B", "A"]], cursors)
    end

    test "enumerator for a relation with a composite primary key using :id" do
      Order.create!(name: "Yellow socks", shop_id: 3)
      Order.create!(name: "Red hat", shop_id: 1)
      Order.create!(name: "Blue jeans", shop_id: 1)

      enum = build_enumerator(relation: Order.all, batch_size: 2)

      order_names = []
      enum.records.each { |record, _cursor| order_names << record.name }

      assert_equal(["Red hat", "Blue jeans", "Yellow socks"], order_names)
    end

    test "parallel partition covers the relation with near-equal partitions" do
      ids = Product.pluck(:id).sort

      partitions = (0...3).map do |instance|
        enum = build_enumerator(instance: instance, instances: 3)
        enum.records.map { |record, _cursor| record.id }
      end

      assert_equal(ids, partitions.flatten.sort)
      partition_sizes = partitions.map(&:size)
      assert_operator(partition_sizes.max - partition_sizes.min, :<=, 1)
    end

    test "parallel partition raises ArgumentError for non-integer primary key" do
      Product.stubs(:column_for_attribute).returns(stub(type: :string))

      enum = build_enumerator(instance: 0, instances: 3)
      error = assert_raises(ArgumentError) { enum.records.first }
      assert_match(/integer primary key/, error.message)
    end

    test "parallel partition raises ArgumentError for composite primary key" do
      enum = build_enumerator(relation: TravelRoute.all, instance: 0, instances: 3)
      error = assert_raises(ArgumentError) { enum.records.first }
      assert_match(/integer primary key/, error.message)
    end

    test "enumerator emits unquoted integer cursor predicates for primary key columns" do
      first_id = Product.order(:id).first.id
      queries = track_queries do
        build_enumerator(batch_size: 1).records.take(2)
      end

      assert(queries.any? { |sql| sql.match?(/`products`\.`id` > #{first_id}\b/) })
    end

    test "deprecated table-qualified strings resolve once without double-qualifying ORDER BY" do
      scope = Product.joins(:comments).distinct
      records, warnings = collect_deprecations(JobIteration::Deprecation) do
        enum = build_enumerator(relation: scope, columns: ["products.created_at", "products.id"], batch_size: 1)
        enum.records.map { |record, _cursor| record }
      end

      assert_equal(scope.order("products.created_at, products.id").to_a, records)
      assert_equal(1, warnings.size)
      assert_includes(warnings.first, "Product.arel_table[:id]")
    end

    test "legacy quoted and schema-qualified columns still use the model's custom type" do
      [1, 2].each { |id| EncodedRecord.create!(id: id) }

      ['"encoded_records"."id"', "`encoded_records`.`id`", "core.encoded_records.id"].each do |name|
        assert_deprecated("Table-qualified cursor column strings", JobIteration::Deprecation) do
          enum = build_enumerator(relation: EncodedRecord.all, columns: [name], cursor: 1)
          assert_equal(2, enum.records.first.last)
        end
      end
    end

    test "Arel attributes distinguish the joined ID from the record ID across batches and resumes" do
      scope = Product.joins(:comments)
      columns = [Comment.arel_table[:id], Product.arel_table[:id]]
      expected = Comment.order(:id).pluck(:id, :product_id)

      assert_not_deprecated(JobIteration::Deprecation) do
        enum = build_enumerator(relation: scope, columns: columns, batch_size: 2)
        rows = enum.records.take(expected.size + 1)
        assert_equal(expected, rows.map(&:last))
        assert_equal(expected.map(&:last), rows.map { |record, _cursor| record.id })

        resumed = build_enumerator(relation: scope, columns: columns, cursor: expected[2], batch_size: 1)
        assert_equal(expected.drop(3), resumed.batches.take(expected.size).map(&:last))
      end
    end

    test "defaults, symbols and bare column names do not warn" do
      assert_not_deprecated(JobIteration::Deprecation) do
        assert_equal(Product.first, build_enumerator.records.first.first)
        assert_equal(Product.first, build_enumerator(columns: [:id]).records.first.first)
        assert_equal(Product.first, build_enumerator(columns: ["id"]).records.first.first)
      end
    end

    test "enumerator serializes custom Active Record attribute types while keeping Ruby cursors" do
      [1, 2, 3].each { |id| EncodedRecord.create!(id: id, name: "record-#{id}") }

      yielded = nil
      queries = track_queries do
        # A comparison against the unencoded ID can repeat the first record indefinitely.
        records = build_enumerator(relation: EncodedRecord.all, batch_size: 1).records
        yielded = records.take(4).map { |record, cursor| [record.id, cursor] }
      end

      assert_equal([[1, 1], [2, 2], [3, 3]], yielded)
      yielded.each { |_id, cursor| assert_instance_of(Integer, cursor) }
      assert(queries.any? { |sql| sql.include?("`encoded_records`.`id` > 'id:0000000001'") })

      [1, "1"].each do |position|
        resumed_enum = build_enumerator(relation: EncodedRecord.all, batch_size: 2, cursor: position).records
        resumed = resumed_enum.take(3).map { |record, cursor| [record.id, cursor] }
        assert_equal([[2, 2], [3, 3]], resumed)
      end
    end

    test "enumerator handles out-of-range integer cursors without raising RangeError" do
      assert_equal([], build_enumerator(cursor: 2**63).records.to_a)
      assert_equal(
        Product.order(:id).pluck(:id),
        build_enumerator(cursor: -(2**64)).records.map { |record, _cursor| record.id },
      )

      Order.create!(name: "Shop 1", shop_id: 1)
      Order.create!(name: "Shop 2", shop_id: 2)
      assert_equal([], build_enumerator(relation: Order.all, columns: [:shop_id, :id], cursor: [2**63, 1]).records.to_a)
      remaining = build_enumerator(relation: Order.all, columns: [:shop_id, :id], cursor: [1, 2**63]).records
      assert_equal(["Shop 2"], remaining.map { |record, _cursor| record.name })
    end

    test "a partial cursor includes records matching the last supplied column" do
      TravelRoute.create!(origin: "A", destination: "B")
      TravelRoute.create!(origin: "B", destination: "A")
      TravelRoute.create!(origin: "B", destination: "C")

      records = build_enumerator(relation: TravelRoute.all, batch_size: 1, cursor: ["B"]).records
      assert_equal([["B", "A"], ["B", "C"]], records.map { |_record, cursor| cursor })
    end

    private

    def build_enumerator(
      relation: Product.all,
      batch_size: 2,
      timezone: nil,
      columns: nil,
      cursor: nil,
      instance: nil,
      instances: nil,
      around_query: nil
    )
      options = {
        batch_size: batch_size,
        timezone: timezone,
        columns: columns,
        cursor: cursor,
        instance: instance,
        instances: instances,
      }
      options[:around_query] = around_query if around_query

      JobIteration::ActiveRecordEnumerator.new(relation, **options)
    end
  end
end
