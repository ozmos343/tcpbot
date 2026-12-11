#!/usr/bin/env ruby
# One n-gram link: a head word and its observed tail words, in the shape persisted to the markov_ngrams table.
class Markov
	# @param head [String] context word
	# @param tail [Array<String>] words observed following it
	def initialize(head, tail)
		@head = head
		@tail = tail
	end
	# @return [Hash] string-keyed row shape used by the SQLite collection layer
	def asHash 
		return { 'head' => @head, 'tail' => @tail }
	end
end
# In-memory n-gram chain builder feeding Markovian; persistence and generation live in the plugin, this only slices text into head/tail links.
class Markovin8or
	# @param arity [Integer] n-gram width (head plus arity-1 tail words)
	def initialize (arity=2)
		@chains = []
		@text = ""
		@arity = arity
	end
	# Appends raw text to the pending corpus; tokenization happens in {#chain}, case is preserved on purpose (chat casing is signal).
	def addText(txt)
		@text << txt
	end
	# @param txt [String, nil] text to slice, or nil to slice everything added via {#addText}
	# @return [Array<Hash>] [{head:, tail:}] links, also kept as current state
	def chain(txt = nil)
		text = ""
		if(txt == nil) #chain what is stored in state
			text = @text
		else #actual text given?
			text = txt
		end
		#puts "markovin #{text}"		
		chains = []
    contents = text # fuck it just store it as we get it. phat database bb
    #contents = text.downcase
		words = contents.strip.split(/ /)
		for idx in 0..words.count #loop through words
			tail = []
			head = words[idx] #head = current word
			break if head == nil
			next if head == ""
			#puts "idx: #{idx}"
			#print " head: #{head}\n"
			for jdx in 1..@arity-1  #tail is cur+1, cur+2, ..., cur + @arity
				#puts "\tjdx\t|\tjdx+idx\n\t#{jdx}\t|\t#{jdx+idx}"
				twd = words[idx+jdx] #get word at idx+jdx
				#puts "\ttail #{jdx}: #{twd}"
				tail.push(twd)
			end
			#puts "\n pushing markov"
			markov = {:head => head, :tail => tail} #make new Markov instance
			#p markov
			chains.push( markov ) ##push markov onto chain list
		end
		@chains = chains #set chains in state to the generated chains
		return chains
	end
	# Collapses links into one row per head with merged tails -- the upsert shape the collection layer's $push handling expects.
	# @param chains [Array<Hash>, nil] defaults to the last {#chain} result
	# @return [Array<Hash>]
	def mongoize(chains=nil)
		chains = @chains if chains == nil
		heads = chains.map { |v|
			v[:head]
		}
		#puts heads.inspect
		markov = {}
		heads.each { |head|
			if(!markov[head]) 
				markov[head] = []
			end
			tails = chains.select { |v| v[:head] == head }.map { |v| v[:tail] }.flatten
			markov[head] = tails
		}
		mkvs = []
		markov.each_pair { |k,v|
			mkvs.push({:head => k, :tails => v})
		}
		return mkvs
	end
end
