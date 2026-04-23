# Minitest 5 compatibility shim — Minitest 6.x removed Object#stub.
class Object
  def stub(method_name, val_or_callable, &block)
    aliased = :"__stub_original_#{method_name}__"
    metaclass = class << self; self; end
    metaclass.alias_method aliased, method_name
    metaclass.define_method(method_name) do |*_args, **_kw|
      val_or_callable.respond_to?(:call) ? val_or_callable.call : val_or_callable
    end
    block.call(self)
  ensure
    metaclass.undef_method method_name
    metaclass.alias_method method_name, aliased
    metaclass.undef_method aliased
  end
end
