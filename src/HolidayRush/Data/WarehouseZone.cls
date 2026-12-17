/// Custom SCO extension table: physical microclimate zones inside CrunchCo Distribution Center.
Class HolidayRush.Data.WarehouseZone Extends (%Persistent, %JSON.Adaptor)
{

Property ZoneId As %String(MAXLEN = 32) [ Required ];

Property LocationId As %String(MAXLEN = 64) [ Required ];

Property Name As %String(MAXLEN = 128) [ Required ];

Property ProductCategories As %String(MAXLEN = 256);

Property MaxHumidityPct As %Numeric(SCALE = 2) [ InitialExpression = 60 ];

Property WarningHumidityPct As %Numeric(SCALE = 2) [ InitialExpression = 52 ];

Property TargetTempC As %Numeric(SCALE = 2) [ InitialExpression = 18 ];

Property DraftFactor As %Numeric(SCALE = 3) [ InitialExpression = 0.7 ];

Property Notes As %String(MAXLEN = 512);

Index ZoneIdIdx On ZoneId [ Unique ];

Index LocationIdx On LocationId;

}
