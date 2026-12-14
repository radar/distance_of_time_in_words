# frozen_string_literal: true

Duel.configure do |c|
  c.library = 'dotiw'
  c.use :benchmark, scripts: 'benchmarks/*.rb'
end
