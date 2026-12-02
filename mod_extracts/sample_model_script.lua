RSS_Class = 'Model';

------ CLASS VARIABLES ----------------------

	local ChildObjs = {
		aura_obj = nil
	};
	local Conditions = {}
	local originalData = nil;
	local state = {
		conditions={Aura=0,Activated =0,Mode= 0	},
		tokens={},
		health={current=-1,max= 9},
		base={size=30,color=Color(1,0.5,1)},
		imageScale=1.5,
		
		moveHistory={},

		referenceCard = { GUID = "", obj = nil},
	
	};

	local UIStatus = {
		Blue = {rotation = -2},
		Red = {rotation = -2},
        White = {rotation = -2},
		Pink = {rotation = -2},
		Black = {rotation = -2},
		Grey = {rotation = -2},
	};

	

------ LIFE CICLE EVENTS --------------------

	function onDestroy()
		if (ChildObjs.aura_obj ~= nil) then ChildObjs.aura_obj.destruct() end
	end

	function onLoad(save)
		save = JSON.decode(save) or {}
		self.setDescription("RSS_Model");
		recoverState(save)

		rebuildAssets()
		self.UI.setXml(ui())
		RefreshModelShape()
		showAura()
	end
	
	function onSave()
		local data={}
		data.state = state;
		data.originalData = originalData ~= nil and originalData or state;
		
		return JSON.encode(data)
	end


	function onUpdate()
		for _, player in ipairs(Player.getPlayers()) do
			if IsPlayerSuscribed(player.color) then
				HUDLookAtPlayer(player);
			end
		end
	end

	function recoverState(save)
		if save.state ~= nil then
			state = save.state;
			state.conditions.Mode = state.conditions.Mode ~= nil and state.conditions.Mode or 0;
		else 
			originalData = save.originalData;
			state.health = originalData.health;
			state.base = originalData.base;
			state.imageScale = originalData.imageScale;
			state.base.color = Color(state.base.color); 
		end
		

		-- TODO Modify State With original Data
	end

------ STATE ACTIONS ------------------------

	function SetInitialState(newState) --Tobe called from the reference card
		state.state = newState.state;
		state.health = newState.health;
		state.base = newState.base;
		state.imageScale = newState.imageScale;
		state.referenceCard = newState.referenceCard;
		--state.name = state.name;
	end

	function ModifyHealth(params)
		state.health.current =math.max(0,  state.health.current + params.amount);	
		SyncHealth()
	end

    function ModifyMaxHealth(params)
        state.health.max =math.max(0,  state.health.max + params.amount);	
        SyncHealth()
    end

	function ModifyAura(params)
		state.conditions.Aura = math.max(0,state.conditions.Aura + params.amount);
		local newScale = 0;
		if state.conditions.Aura > 0 then
			newScale = state.conditions.Aura+(state.base.size/50);
		end

		ChildObjs.aura_obj.setScale(Vector(newScale,1,newScale));
		SyncCondition("Aura")
	end

	function ModifyCondition(params)
		local previousValue = state.conditions[params.name];
		if  params.amount == 0 then -- toggle
			state.conditions[params.name] = math.max(0,1 - state.conditions[params.name]);	
		else
			if Conditions[params.name].loop ~= nil  then
				state.conditions[params.name] = math.max(0,(state.conditions[params.name] + params.amount + Conditions[params.name].loop)% Conditions[params.name].loop) ;	
			else
				state.conditions[params.name] = math.max(0,state.conditions[params.name] + params.amount);	
			end
		end
		local states  = self.getData();
	
		if params.name == 'Mode' then
			Sync()
		elseif params.name == 'Activated' then
			if state.conditions.Activated == 1 then
				SyncCondition("Activated")

			else
				state.conditions.Activated = 0
				SyncCondition("Activated")
			end
		else
			print (self.getData().Nickname .. [[: ']] .. params.name .. [[' ]] .. previousValue .. [[->]] .. state.conditions[params.name])
			SyncCondition(params.name)
		end

	end

	function ModifyMoveRange(params)
		state.move.moveRange = math.max(0, state.move.moveRange + params.amount);
	end

------ MODEL MANIPULATION -------------------
	
	function AuraFollowObject(params)
		if ChildObjs.aura_obj ~= nil then
			ChildObjs.aura_obj.setVar('parent',params.obj);
		end
	end

	function AuraResetFollow()
		if ChildObjs.aura_obj ~= nil then
			ChildObjs.aura_obj.setVar('parent',self);
		end
	end

	function RefreshModelShape()
		local attachments = self.getAttachments()
		for key,value in pairs(attachments) do
			modelElement = self.removeAttachment(0)
			modelElement.setCustomObject({
				image_scalar = tonumber(state.imageScale * 1.2)
			});
			-- modelElement.getComponent('MeshCollider').set('enabled',false)
			self.addAttachment(modelElement)
		end 
		local baseScale = state.base.size / 25;
		self.setScale(Vector(baseScale,0.75,baseScale))
		RefreshBaseColor()
	end
	
	function RefreshBaseColor()
		if state.conditions.Activated == 0 then
			self.setColorTint(state.base.color)
		else
			self.setColorTint( Color(state.base.color):lerp(Color.white, 0.45) )
		end
	end
------ UI GENERATION ------------------------
	function calculatePlayerRotation()
		for _, player in ipairs(Player.getPlayers()) do
			UIStatus[player.color].rotation = player.getPointerRotation() - self.getRotation().y + 180;
		end
	end
	function Sync()
		self.UI.setXml(ui())
		--propagateToReferenceCard()
	end
	
	function SyncCondition(name)
		local secondary = Conditions[name].secondary;
		local imageName = (secondary == nil and name or (state.conditions[name] > 1 and name or secondary));
	
		for k,color in pairs({'Red', 'Blue','Grey','Black','Pink','White'}) do
			self.UI.setAttributes(color.."_ConditionImage_".. name, {
				color= Conditions[imageName].color .. (state.conditions[name] > 0  and 'ff' or '66'),
				image= imageName,
			});
			self.UI.setAttributes(color.."_ConditionText_".. name, {
				active= (Conditions[name].stacks and state.conditions[name] > 0 and 'true' or 'false'),
				text= state.conditions[name] 
			});
		end

		if name == "Activated" then
			RefreshBaseColor()
		end
	end	
	
	function SyncHealth()
		for k,color in pairs({'Red', 'Blue','Grey','Black','Pink','White'}) do
			self.UI.setAttributes( color .. "_HealthBar_Text", {
				text = state.health.current.. [[/]] .. state.health.max
			});
			self.UI.setAttributes(color .. "_HealthBar", {
				percentage= (state.health.current / state.health.max * 100)
			});
		end
	end	

	function IsPlayerSuscribed(color)
		-- print(color .. " -> " ..  ((UIStatus[color] ~= nil) and 'true' or 'false') )
		return UIStatus[color] ~= nil;
	end

	function HUDLookAtPlayer(player)
		local playerRotation  = player.getPointerRotation();
		if playerRotation == nil then playerRotation = 0 end;
		local pointerRotation = playerRotation - self.getRotation().y +180;
		pointerRotation = math.floor((pointerRotation+15) / 30)
		if pointerRotation ~= UIStatus[player.color].rotation then
			self.UI.setAttribute(player.color .. '_PlayerHUDPivot','rotation','0 0 '.. -30 * pointerRotation  )
			UIStatus[player.color].rotation = pointerRotation;
		end
	end

	function ui() 
		return [[
			<Panel color="#FFFFFFff" height="0" width="0" rectAlignment="MiddleCenter" childForceExpandWidth="true" >]]..
			PlayerHUDPivot('Blue')..
			PlayerHUDPivot('Red')..
			PlayerHUDPivot('Grey')..
			PlayerHUDPivot('Black')..
            PlayerHUDPivot('White')..
			PlayerHUDPivot('Pink')..
			[[</Panel>
		]];
	end

	function rebuildAssets()
		local assets = {};
		for conditionName, value in pairs(Conditions) do
			assets[#assets+1]={name=conditionName , url = value.url};
		end

		self.UI.setCustomAssets(assets)
	end

	function PlayerHUDPivot(color)
		return [[
			<Panel id=']]..color..[[_PlayerHUDPivot' visibility=']]..color..[[' height="160" width="100" position='0 0 -340' rotation='0 0 ]] .. - UIStatus[color].rotation .. [[' rectAlignment="MiddleCenter" childForceExpandWidth="false">
		
			]]..(state.health.max > 0 and (state.conditions.Mode == 0 and PlayerHUDContainer(color) or Compact_PlayerHUD(color)) or Compact_PlayerHealthLessHUD(color))..[[
		</Panel>
		]]
	end

    function Compact_PlayerHealthLessHUD(color)
		return [[
			<Panel id='PlayerHUD_Container' active='true' height="80" width="60" rectAlignment="MiddleCenter"  rotation='-35 0 0' position='0 0 0' childForceExpandWidth="false">]]..
			HUDConditions(color) ..
			[[</Panel>
		]]
	end
	
	function Compact_PlayerHUD(color)
		return [[
			<Panel id='PlayerHUD_Container' active='true' height="80" width="60" rectAlignment="MiddleCenter"  rotation='-35 0 0' position='0 0 0' childForceExpandWidth="false">]]..
			Compact_HUDConditions(color) ..
				[[<ProgressBar width="100%" height="20" id="]] .. color .. [[_HealthBar" color='#00000080' fillImageColor="#44AA22FF" percentage="]] ..(state.health.current / state.health.max * 100) .. [[" textColor="#00000000"/>  ]] ..
				[[<Text id=']] .. color .. [[_HealthBar_Text' fontSize='18' height="20" onClick='UI_ModifyHealth' text=']] .. state.health.current.. [[/]] .. state.health.max.. [[' color='#ffffff' fontStyle='Bold' outline='#000000' outlineSize='1 1' />]] ..
			[[</Panel>
		]]
	end


	function PlayerHUDContainer(color)
		return [[
			<Panel id='PlayerHUD_Container' active='true' height="80" width="128" rectAlignment="MiddleCenter"  rotation='-35 0 0' position='0 50 0' childForceExpandWidth="false">]]..
				HUDConditions(color) ..
				[[<ProgressBar width="100%" height="30" id="]] .. color .. [[_HealthBar" color='#00000080' fillImageColor="#44AA22FF" percentage="]] ..(state.health.current / state.health.max * 100) .. [[" textColor="#00000000"/>  ]] ..
				[[<Text id=']] .. color .. [[_HealthBar_Text' fontSize='25' height="30" onClick='UI_ModifyHealth' text=']] .. state.health.current.. [[/]] .. state.health.max.. [[' color='#ffffff' fontStyle='Bold' outline='#000000' outlineSize='1 1' />]] ..
			[[</Panel>
		]]
	end

	function Compact_HUDConditions(color)
		local size = 18;
		local size2 = 10;
		
		return [[<Panel width="100%" rectAlignment="MiddleLeft" position='0 0 0' > ]]..

        HUDMaxHealth(color,"MaxHealth",3.5 ,0,size) ..
		HUDSingleCondition(color,"Aura", 1.5 ,-1,size) ..
		HUDSingleCondition(color,"Activated", 0.5 ,-1,size) ..
		HUDSingleCondition(color,"Mode", 2.5 ,-1,size) ..
		
		[[</Panel>]]
	end

	function HUDConditions(color)
		local size = 30;
		return [[<Panel width="100%" rectAlignment="MiddleLeft" position='0 0 0' > ]]..

		HUDSingleCondition(color,"Aura", 4 ,0,size) ..
		HUDSingleCondition(color,"Activated", 5 ,0,size) ..
		[[</Panel>]]
	end


	function UI_ModifyCondition(alt,name) if alt ~= '-3' then ModifyCondition({name=name,amount= (alt == '-1' and 1 or (alt == '-2' and -1) or 0 ) }) end end
	function UI_ModifyAura(p,alt) if alt ~= '-3' then ModifyAura({amount= (alt == '-1' and 1 or (alt == '-2' and -1) or 0 ) }) end end
	function UI_ModifyHealth(p,alt) if alt ~= '-3' then ModifyHealth({amount= (alt == '-1' and -1 or (alt == '-2' and 1) or 0 ) }) end end
    function UI_ModifyMaxHealth(p,alt) if alt ~= '-3' then ModifyMaxHealth({amount= (alt == '-1' and 1 or (alt == '-2' and -1) or 0 ) }) end end
	function UI_ModifyMode(p,alt)  UI_ModifyCondition(alt,"Mode") end
	function UI_ModifyActivated(p,alt)  UI_ModifyCondition(alt,"Activated") end


	function HUDSingleCondition(color,name,x,y,size)
	
		local id = "ConditionFrame_" .. name ;
		return [[<Panel id="]] .. id ..[[" width="]] ..size..[[" height="]] ..size..[[" alignment='LowerLeft' position=']] ..((x* (size +2)) - (1.5*size + 2)).. [[ ]] .. y*( (size +2)) .. [[ 0' ]] .. 
		[[onClick='UI_Modify]] .. name ..[[()'>]] ..
			HUDSingleConditionBody(color,name,size)..
		[[</Panel>]];
	end

    function HUDMaxHealth(color,name,x,y,size)
	
	    local id = "ConditionFrame_" .. name ;
		return [[<Panel id="]] .. id ..[[" width="]] ..size..[[" height="]] ..size..[[" alignment='LowerLeft' position=']] ..((x* (size +2)) - (1.5*size + 2)).. [[ ]] .. y*( (size +2)) .. [[ 0' ]] .. 
		[[onClick='UI_Modify]] .. name ..[[()'>]] .. [[</Panel>]];
	end

	function HUDSingleConditionBody(color,name,size)
		local secondary = Conditions[name].secondary;
		local imageName = (secondary == nil and name or (state.conditions[name] > 1 and name or secondary));
		local colorBlock = Conditions[imageName].color .. (state.conditions[name] > 0  and 'ff' or '66'); --.. [[|]] .. Conditions[imageName].color .. [[ff|#00000000|#00000000]];
	
		return [[
			<Image id="]]..color ..[[_ConditionImage_]]..name ..[[" image="]] .. imageName .. [[" color="]] .. colorBlock .. [[" rectAlignment='LowerLeft' width=']] ..size..[[' height=']] ..size..[['/>
			<Text  id="]]..color ..[[_ConditionText_]]..name ..[[" active=']] .. (Conditions[name].stacks and state.conditions[name] > 0 and 'true' or 'false')  ..[['  fontSize=']] ..math.floor(size*0.85)..[[' text=']] .. state.conditions[name] .. [[' color='#ffffff' fontStyle='Bold'  rectAlignment='LowerLeft' outline='#000000' outlineSize='1 1' />
		]]
	end


	Conditions = {
		Aura = { url="https://raw.githubusercontent.com/RobMayer/TTSLibrary/master/ui/movenode.png", color="#99aa22", stacks=true },
		Activated  = { url="https://raw.githubusercontent.com/RobMayer/TTSLibrary/master/ui/flag.png", color="#bbbb22", stacks=false },
		Mode  = { url="https://raw.githubusercontent.com/RobMayer/TTSLibrary/master/ui/gear.png", color="#bbffbb", stacks=false, loop = 2 }
		
	}

------ Object SPAWMERS ----------------------

	function showAura()

		local a=(state.conditions.Aura > 0) and (state.conditions.Aura+(state.base.size/50)) or 0; --based on model base size
		
		local me = self
		local clr = self.getColorTint()
			ChildObjs.aura_obj=spawnObject({
			type='custom_model',
			position=self.getPosition(),
			rotation=self.getRotation(),
			scale={a,1,a},
			mass=0,
			use_gravity=false,
			sound=false,
			snap_to_grid=false,
			callback_function=function(b)
				b.setColorTint(clr)
				b.setVar('parent',self)
				b.setLuaScript([[
					local lastParent = nil
					local clock = 2
					function onLoad() 
						(self.getComponent('BoxCollider') or self.getComponent('MeshCollider')).set('enabled',false)
						Wait.condition(
							function() 
								(self.getComponent('BoxCollider') or self.getComponent('MeshCollider')).set('enabled',false) 
							end, 
							function() 
								return not(self.loading_custom) 
							end
						) 
					end 
					function onUpdate() 
						if (parent ~= nil) then 
							if clock < 0 then
								clock = 2;
								if self.getPosition():distance(parent.getPosition()) > 0.01 then
									self.setPosition(parent.getPosition())
									self.setRotation(parent.getRotation()) 
								end
							else
								clock = clock - 1
							end
						else 
							self.destruct() 
						end 
					end
				]])
				b.getComponent('MeshRenderer').set('receiveShadows',false)
				b.mass=0
				b.bounciness=0
				b.drag=0
				b.use_snap_points=false
				b.use_grid=false
				b.use_gravity=false
				b.auto_raise=false
				b.auto_raise=false
				b.sticky=false
				b.interactable=false
			end
		})
		ChildObjs.aura_obj.setCustomObject({
			mesh='https://raw.githubusercontent.com/RobMayer/TTSLibrary/master/components/arcs/round0.obj',
			collider='https://raw.githubusercontent.com/RobMayer/TTSLibrary/master/utility/null_COL.obj',
			material=3,
			specularIntensity=0,
			cast_shadows=false
		})
	end

		function showAura()

		local a=(state.conditions.Aura > 0) and (state.conditions.Aura+(state.base.size/50)) or 0; --based on model base size
		
		local me = self
		local clr = self.getColorTint()
			ChildObjs.aura_obj=spawnObject({
			type='custom_model',
			position=self.getPosition(),
			rotation=self.getRotation(),
			scale={a,1,a},
			mass=0,
			use_gravity=false,
			sound=false,
			snap_to_grid=false,
			callback_function=function(b)
				b.setColorTint(clr)
				b.setVar('parent',self)
				b.setLuaScript([[
					local lastParent = nil
					local clock = 2
					function onLoad() 
						(self.getComponent('BoxCollider') or self.getComponent('MeshCollider')).set('enabled',false)
						Wait.condition(
							function() 
								(self.getComponent('BoxCollider') or self.getComponent('MeshCollider')).set('enabled',false) 
							end, 
							function() 
								return not(self.loading_custom) 
							end
						) 
					end 
					function onUpdate() 
						if (parent ~= nil) then 
							if clock < 0 then
								clock = 2;
								if self.getPosition():distance(parent.getPosition()) > 0.01 then
									self.setPosition(parent.getPosition())
									self.setRotation(parent.getRotation()) 
								end
							else
								clock = clock - 1
							end
						else 
							self.destruct() 
						end 
					end
				]])
				b.getComponent('MeshRenderer').set('receiveShadows',false)
				b.mass=0
				b.bounciness=0
				b.drag=0
				b.use_snap_points=false
				b.use_grid=false
				b.use_gravity=false
				b.auto_raise=false
				b.auto_raise=false
				b.sticky=false
				b.interactable=false
			end
		})
		ChildObjs.aura_obj.setCustomObject({
			mesh='https://raw.githubusercontent.com/RobMayer/TTSLibrary/master/components/arcs/round0.obj',
			collider='https://raw.githubusercontent.com/RobMayer/TTSLibrary/master/utility/null_COL.obj',
			material=3,
			specularIntensity=0,
			cast_shadows=false
		})
	end

------ END ----------------------------------