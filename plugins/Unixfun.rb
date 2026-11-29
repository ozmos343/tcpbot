require 'cinch'
require 'shellwords'
require_relative '../classes/Util.rb'
class Unixfun
	include Cinch::Plugin
	include Util::PluginHelper
	set :prefix, /^:/
	@clist = %w{unix unix.fortune unix.cowsay unix.figlet}
	@@commands["unix"] = ":unix - display a random *nix fortune"
	@@commands["unix.fortune"] = ":unix.fortune - *nix fortunes"
	@@commands["unix.cowsay"] = ":unix.cowsay <string> - cowsay <string>"
	@@commands["unix.figlet"] = ":unix.figlet <string> - figlet banner <string>"
	@@commands["fortune"] = ":fortune(s): *nix fortunes"
	@@commands["figlet"] = ":figlet <string>: invoke figlet with string"
	@@commands["cowsay"] = ":cowsay <string>: invoke cowsay with string"

	# Hierarchical matches
	match /unix$/, method: :fortune
	match /unix\.fortune$/, method: :fortune
	match /unix\.cowsay (.+)/, method: :cowsay
	match /unix\.figlet (.+)/, method: :figlet

	# Legacy aliases
	match /fortunes?/, method: :fortune
	match /cowsay (.+)/, method: :cowsay
	match /figlet (.+)/, method: :figlet
	def fortune(m)
		do_proc(m,'fortune')
	end
	def cowsay(m, str) 
		puts "cowsay #{str.shellescape}"
		do_proc(m,'cowsay ' + str.shellescape)
	end
	def figlet(m, str)
		puts "figlet #{str.shellescape}"
		do_proc(m,'figlet ' + str.shellescape)
	end	
	def do_proc(m,name)
		output = IO.popen(name)
		output.readlines.each { |line| 
			m.reply line
		}			
	end
end
